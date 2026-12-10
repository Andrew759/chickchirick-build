#!/usr/bin/env bash
#
# wait-gitlab.sh — ждёт готовности GitLab и печатает root-пароль + URL
#

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONTAINER="chickchirick-gitlab"

if [[ -f "${SCRIPT_DIR}/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "${SCRIPT_DIR}/.env"
  set +a
fi

GITLAB_HOST="${GITLAB_HOST:-127.0.0.1}"
GITLAB_HTTP_PORT="${GITLAB_HTTP_PORT:-8929}"
GITLAB_SSH_PORT="${GITLAB_SSH_PORT:-2424}"
GITLAB_REGISTRY_PORT="${GITLAB_REGISTRY_PORT:-5050}"
GITLAB_URL="${GITLAB_EXTERNAL_URL:-http://${GITLAB_HOST}:${GITLAB_HTTP_PORT}}"
GITLAB_REGISTRY_URL="${GITLAB_REGISTRY_URL:-http://${GITLAB_HOST}:${GITLAB_REGISTRY_PORT}}"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

info()  { echo -e "${CYAN}→${NC} $*"; }
ok()    { echo -e "${GREEN}✓${NC} $*"; }
err()   { echo -e "${RED}✗${NC} $*" >&2; }

if ! docker ps --format '{{.Names}}' | grep -q "^${CONTAINER}$"; then
  err "Контейнер ${CONTAINER} не запущен"
  exit 1
fi

info "Ожидание готовности GitLab (первый старт 5–15 минут)..."
echo

max=120
i=0
while (( i < max )); do
  status="$(docker inspect --format='{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "${CONTAINER}" 2>/dev/null || echo "unknown")"
  if [[ "$status" == "healthy" ]]; then
    break
  fi
  if curl -fsS -o /dev/null --max-time 3 "${GITLAB_URL}/-/health" 2>/dev/null; then
    break
  fi
  # fallback на 127.0.0.1
  if curl -fsS -o /dev/null --max-time 3 "http://127.0.0.1:${GITLAB_HTTP_PORT}/-/health" 2>/dev/null; then
    break
  fi
  printf "\r  [%02d/%02d] status=%s   " "$i" "$max" "$status"
  sleep 5
  ((i++)) || true
done
echo

if (( i >= max )); then
  err "Таймаут. Смотри логи: docker logs ${CONTAINER}"
  exit 1
fi

ok "GitLab готов: ${GITLAB_URL}"
echo

root_pass="${GITLAB_ROOT_PASSWORD:-changeme123456}"
generated="$(docker exec "${CONTAINER}" grep 'Password:' /etc/gitlab/initial_root_password 2>/dev/null | awk '{print $2}' || true)"

echo "=============================================="
echo "  GitLab UI:    ${GITLAB_URL}"
echo "  Login:        root"
if [[ -n "$generated" ]]; then
  echo "  Password:     ${generated}"
  echo "  (из /etc/gitlab/initial_root_password)"
else
  echo "  Password:     ${root_pass}"
fi
echo "  SSH git:      ssh://git@${GITLAB_HOST}:${GITLAB_SSH_PORT}"
echo "  Registry:     ${GITLAB_REGISTRY_URL}"
echo "=============================================="
echo
info "Дальше: make gitlab-register"
