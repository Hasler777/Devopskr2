#!/usr/bin/env bash
# Аудит конфигурации сервера devops-vm.
# Запуск на сервере: scripts/audit.sh ; код возврата 0 — все проверки пройдены, 1 — есть нарушения.
set -uo pipefail

PASS=0; FAIL=0

check() {
    local desc="$1" expected="$2" actual="$3"
    if [[ "$actual" == "$expected" ]]; then
        echo " [OK]    $desc"; ((PASS++))
    else
        echo " [FAIL] $desc (ожидалось: '$expected', получено: '$actual')"; ((FAIL++))
    fi
}

echo "Аудит конфигурации: $(hostname -f), $(date '+%Y-%m-%d %H:%M')"

if ! sudo true; then                     # при необходимости пароль запрашивается здесь один раз
    echo " [FAIL] Нет прав sudo — проверки выполнить невозможно"; exit 1
fi

echo "[1] Служба SSH"
SSHD_T="$(sudo sshd -T 2>/dev/null)"
check "Вход от имени root запрещён"        "no" "$(awk '/^permitrootlogin/{print $2}' <<<"$SSHD_T")"
check "Парольная аутентификация отключена" "no" "$(awk '/^passwordauthentication/{print $2}' <<<"$SSHD_T")"
# директива Port накапливается: проверяем все прослушиваемые порты, 22 среди них быть не должно
SSH_PORTS="$(awk '/^port /{print $2}' <<<"$SSHD_T" | sort -un | paste -sd' ' -)"
check "Порт SSH отличен от 22"             "yes" \
      "$([[ -n "$SSH_PORTS" && ! " $SSH_PORTS " =~ " 22 " ]] && echo yes || echo "no (port=${SSH_PORTS:-?})")"
check "MaxAuthTries равно 3"               "3"  "$(awk '/^maxauthtries/{print $2}' <<<"$SSHD_T")"

echo "[2] Межсетевой экран"
UFW_V="$(sudo ufw status verbose 2>/dev/null)"
check "Межсетевой экран активен" "active" "$(awk '/^Status:/{print $2}' <<<"$UFW_V")"
check "Политика входящего трафика deny" "deny" \
      "$(grep '^Default:' <<<"$UFW_V" | grep -o '[a-z]* (incoming)' | awk '{print $1}')"

echo "[3] Учётные записи"
awk -F: '$3>=1000 && $3<65534 {printf "              %s (uid=%s)\n",$1,$3}' /etc/passwd

echo "[4] Веб-сервер"
SITE_DIR="/var/www/devops-site"
CERT="/etc/ssl/certs/devops.crt"
KEY="/etc/ssl/private/devops.key"
# порог в днях: аргумент окружения допускается только для проверки отказа и не может быть меньше 30
CERT_MIN_DAYS="${CERT_MIN_DAYS:-30}"
[[ "$CERT_MIN_DAYS" =~ ^[0-9]{1,4}$ && "$CERT_MIN_DAYS" -ge 30 ]] || CERT_MIN_DAYS=30
check "Служба nginx активна" "active" "$(systemctl is-active nginx 2>/dev/null)"
check "Конфигурация nginx корректна" "0" "$(sudo nginx -t >/dev/null 2>&1; echo $?)"
check "Сертификат действует ещё не менее ${CERT_MIN_DAYS} дн." "0" \
      "$(openssl x509 -checkend $((CERT_MIN_DAYS * 86400)) -noout -in "$CERT" >/dev/null 2>&1; echo $?)"
if sudo test -d "$SITE_DIR"; then
    WW="$(sudo find "$SITE_DIR" ! -type l -perm -o+w | wc -l | tr -d ' ') файлов"
else
    WW="нет каталога $SITE_DIR"
fi
check "Нет файлов ресурса, доступных на запись всем" "0 файлов" "$WW"
check "Права закрытого ключа TLS равны 600" "600" "$(sudo stat -c '%a' "$KEY" 2>/dev/null || echo 'нет файла')"

echo "[5] Контейнеризация"
APP_ENV="$HOME/app/.env"
check "Служба docker активна" "active" "$(systemctl is-active docker 2>/dev/null)"
check "Контейнер СУБД в состоянии healthy" "healthy" \
      "$(docker inspect -f '{{.State.Health.Status}}' app-db-1 2>/dev/null || echo 'нет контейнера')"
# порты 5000 и 5432 допустимы только на 127.0.0.1
if SS_OUT="$(ss -tlnH 2>/dev/null)"; then
    EXPOSED="$(awk '{print $4}' <<<"$SS_OUT" | grep -E ':(5000|5432)$' \
               | grep -vE '^127\.0\.0\.1:' | sort -u | paste -sd' ' -)"
else
    EXPOSED="ошибка ss"
fi
check "Порты 5000 и 5432 не прослушиваются нигде, кроме 127.0.0.1" "нет" "${EXPOSED:-нет}"
check "Права файла ${APP_ENV} равны 600" "600" "$(stat -c '%a' "$APP_ENV" 2>/dev/null || echo 'нет файла')"

echo "Пройдено: $PASS, не пройдено: $FAIL"
[[ $FAIL -eq 0 ]] && exit 0 || exit 1
