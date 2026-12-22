#!/usr/bin/env bash
# Доставка статического ресурса на devops-vm
# Использование: scripts/deploy.sh [--dry-run]
set -euo pipefail

REMOTE="devops"                     # псевдоним из ~/.ssh/config (ПР № 5, шаг 1.6)
REMOTE_DIR="/var/www/devops-site"
SITE_URL="https://devops.local"
CA_CERT="${HOME}/devops.crt"
REPO_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
LOCAL_DIR="${REPO_ROOT}/site/"
SSH_OPTS="ssh -o BatchMode=yes -o ConnectTimeout=5"

err() { echo "deploy: $*" >&2; }

# 1. Разбор аргумента --dry-run
DRY_RUN=""
if [[ $# -gt 1 ]]; then
    err "слишком много аргументов (допустимо: [--dry-run])"; exit 2
fi
case "${1:-}" in
    "")        ;;
    --dry-run) DRY_RUN="--dry-run" ;;
    *)         err "неизвестный аргумент: $1 (допустимо: --dry-run)"; exit 2 ;;
esac

# 2. Проверки по требованиям 4 и 5
if [[ ! -f "${LOCAL_DIR}index.html" ]]; then
    err "нет файла site/index.html — доставка отменена (флаг --delete удалил бы главную страницу)"
    exit 1
fi
# изменения отслеживаемых файлов (в рабочей копии и в индексе), а также любые неотслеживаемые
# и игнорируемые файлы в site/ (.DS_Store, *.swp): на сервер должно попасть ровно содержимое коммита
if [[ -n "$(git -C "$REPO_ROOT" status --porcelain --untracked-files=no)" \
   || -n "$(git -C "$REPO_ROOT" status --porcelain --ignored -- site/)" ]]; then
    err "в репозитории есть незафиксированные изменения — доставка отменена"
    { git -C "$REPO_ROOT" status --short --untracked-files=no
      git -C "$REPO_ROOT" status --short --ignored -- site/; } | sort -u >&2
    exit 1
fi
COMMIT="$(git -C "$REPO_ROOT" rev-parse --short HEAD)"

# openrsync (штатный в macOS) не поддерживает --chmod — нужен rsync 3.x (brew install rsync)
RSYNC_VERSION="$(rsync --version 2>/dev/null || true)"
if [[ ! "$RSYNC_VERSION" =~ ^rsync\ +version\ 3 ]]; then
    err "требуется rsync версии 3.x (штатный openrsync не поддерживает --chmod)"
    exit 1
fi

# 3. Синхронизация: одно SSH-соединение, точная копия site/ с правами 755/644
if ! rsync -avz --delete --chmod=D755,F644 ${DRY_RUN} -e "$SSH_OPTS" \
        "$LOCAL_DIR" "${REMOTE}:${REMOTE_DIR}/"; then
    err "синхронизация не выполнена (сервер недоступен или ключ не принят)"
    exit 1
fi

# 4. При --dry-run — завершение без проверки доступности
if [[ -n "$DRY_RUN" ]]; then
    echo "deploy: пробный запуск, сервер не изменён (коммит ${COMMIT})"
    exit 0
fi

# 5. Проверка доступности с проверкой сертификата
if ! curl -fsS -o /dev/null --max-time 10 --cacert "$CA_CERT" "$SITE_URL/"; then
    err "ресурс ${SITE_URL} недоступен после доставки"
    exit 1
fi
echo "deploy: успешно, доставлен коммит ${COMMIT}"
