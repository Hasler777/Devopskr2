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

echo "Пройдено: $PASS, не пройдено: $FAIL"
[[ $FAIL -eq 0 ]] && exit 0 || exit 1
