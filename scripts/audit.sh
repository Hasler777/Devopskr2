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

echo "[6] Контрольная работа № 2"
KR2_DIR="$HOME/kr2"
KR2_PORT=8003                                  # вариант 3: stats.devops.local
KR2_CERT="/etc/ssl/certs/kr2.crt"
if [[ -f "$KR2_DIR/docker-compose.yml" ]]; then
    REDIS_ID="$(docker compose --project-directory "$KR2_DIR" ps -q redis 2>/dev/null)"
    check "Контейнер сервиса redis в состоянии healthy" "healthy" \
          "$( [[ -n "$REDIS_ID" ]] && docker inspect -f '{{.State.Health.Status}}' "$REDIS_ID" 2>/dev/null || echo 'нет контейнера')"
    # docker compose port выводит одну привязку; при "8003:8003" их две (0.0.0.0 и ::),
    # поэтому дополнительно собираем все привязки контейнера
    APP_PUB="$(docker compose --project-directory "$KR2_DIR" port app "$KR2_PORT" 2>/dev/null)"
    APP_ID="$(docker compose --project-directory "$KR2_DIR" ps -q app 2>/dev/null)"
    APP_PUB_ALL="$( [[ -n "$APP_ID" ]] && docker inspect -f \
        '{{range $p, $b := .NetworkSettings.Ports}}{{range $b}}{{.HostIp}}:{{.HostPort}} {{end}}{{end}}' \
        "$APP_ID" 2>/dev/null | xargs)"
    check "Порт ${KR2_PORT} опубликован только на 127.0.0.1" "127.0.0.1:${KR2_PORT}" \
          "$( [[ "$APP_PUB" == "127.0.0.1:${KR2_PORT}" && "$APP_PUB_ALL" == "127.0.0.1:${KR2_PORT}" ]] \
              && echo "$APP_PUB" || echo "compose=${APP_PUB:-нет}, inspect=${APP_PUB_ALL:-нет}")"
else
    check "Каталог проекта ${KR2_DIR} существует" "да" "нет"
fi
check "Права файла ${KR2_DIR}/.env равны 600" "600" "$(stat -c '%a' "$KR2_DIR/.env" 2>/dev/null || echo 'нет файла')"
check "Сертификат kr2.crt действует ещё не менее 30 дн." "0" \
      "$(openssl x509 -checkend $((30 * 86400)) -noout -in "$KR2_CERT" >/dev/null 2>&1; echo $?)"
KR2_LINK="/etc/nginx/sites-enabled/kr2"
check "Ресурс kr2 активирован" "/etc/nginx/sites-available/kr2" \
      "$( [[ -L "$KR2_LINK" && -e "$KR2_LINK" ]] && readlink -f "$KR2_LINK" || echo 'нет действующей ссылки')"

echo "Пройдено: $PASS, не пройдено: $FAIL"
[[ $FAIL -eq 0 ]] && exit 0 || exit 1
