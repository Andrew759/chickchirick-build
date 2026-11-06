#!/usr/bin/env bash
#
# wait-gitlab.sh — ждёт, пока GitLab полностью поднимется, и печатает
# пароль root + URL.
#

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GITLAB_URL="${GITLAB_EXTERNAL_URL:-http://localhost:8929}"
CONTAINER="chickchirick-gitlab"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

info()  { echo -e "${CYAN}→${NC} $*"; }
ok()    { echo -e "${GREEN}✓${NC} $*"; }
warn()  { echo -e "${YELLOW}!${NC} $*"; }
err()   { echo -e "${RED}✗${NC} $*" >&2; }

if ! docker ps --format '{{.Names}}' | grep -q "^${CONTAINER}$"; then
  err "Контейнер ${CONTAINER} не запущен"
  exit 1
fi

info "Ожидание готовности GitLab (первый старт может занять 3–8 минут)..."
echo

max=90
i=0
while (( i < max )); do
  status="$(docker inspect --format='{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "${CONTAINER}" 2>/dev/null || echo "unknown")"
  if [[ "$status" == "healthy" ]]; then
    break
  fi
  # fallback по HTTP
  if curl -fsS -o /dev/null --max-time 3 "${GITLAB_URL}/-/health" 2>/dev/null; then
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

# Пароль из .env или дефолт
root_pass="$(grep -E '^GITLAB_ROOT_PASSWORD=' "${SCRIPT_DIR}/.env" 2>/dev/null | cut -d= -f2- || true)"
root_pass="${root_pass:-changeme123456}"

# Иногда GitLab генерирует свой пароль — пробуем достать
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
echo "  SSH git:      ssh://git@localhost:2424"
echo "  Registry:     localhost:5050"
echo "=============================================="
echo
info "Дальше: зарегистрируй runner → make gitlab-register"
echo "  или:  ./register-runner.sh"
