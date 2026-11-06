#!/usr/bin/env bash
#
# register-runner.sh — регистрирует GitLab Runner после первого запуска GitLab
#
# Использование:
#   ./register-runner.sh
#   ./register-runner.sh --token <RUNNER_TOKEN>
#
# Token (glrt-...) берётся в:
#   Admin Area → CI/CD → Runners → New instance runner → Create runner
#   или Project → Settings → CI/CD → Runners → New project runner
#

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUNNER_CONTAINER="chickchirick-gitlab-runner"
GITLAB_URL="${GITLAB_EXTERNAL_URL:-http://localhost:8929}"
# Внутри docker-сети runner видит GitLab по имени сервиса
# URL для register: из контейнера runner доступен сервис gitlab
# host.docker.internal работает на Docker Desktop; на Linux — через extra_hosts
GITLAB_INTERNAL_URL="${GITLAB_RUNNER_URL:-http://gitlab:8929}"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

info()  { echo -e "${CYAN}→${NC} $*"; }
ok()    { echo -e "${GREEN}✓${NC} $*"; }
warn()  { echo -e "${YELLOW}!${NC} $*"; }
err()   { echo -e "${RED}✗${NC} $*" >&2; }

need_docker() {
  if ! command -v docker &>/dev/null; then
    err "docker не найден"
    exit 1
  fi
}

wait_gitlab() {
  info "Жду, пока GitLab станет healthy..."
  local max=60
  local i=0
  while (( i < max )); do
    if docker inspect --format='{{.State.Health.Status}}' chickchirick-gitlab 2>/dev/null | grep -q healthy; then
      ok "GitLab healthy"
      return 0
    fi
    if curl -fsS -o /dev/null --max-time 3 "${GITLAB_URL}/-/health" 2>/dev/null; then
      ok "GitLab отвечает на ${GITLAB_URL}"
      return 0
    fi
    echo -n "."
    sleep 5
    ((i++)) || true
  done
  err "GitLab не поднялся за отведённое время"
  exit 1
}

get_token() {
  if [[ -n "${1:-}" ]]; then
    echo "$1"
    return
  fi

  local root_pass
  root_pass="$(grep -E '^GITLAB_ROOT_PASSWORD=' "${SCRIPT_DIR}/.env" 2>/dev/null | cut -d= -f2- || true)"
  root_pass="${root_pass:-changeme123456}"

  echo
  warn "Нужен runner authentication token (glrt-...)."
  echo
  echo "  1. Открой ${GITLAB_URL}"
  echo "  2. Войди как root / ${root_pass}"
  echo "  3. Admin Area (иконка гаечного ключа) → CI/CD → Runners"
  echo "  4. New instance runner → tags: docker,local,chickchirick → Create runner"
  echo "  5. Скопируй token (начинается с glrt-)"
  echo
  read -r -p "Вставь runner token: " token
  if [[ -z "$token" ]]; then
    err "Token пустой"
    exit 1
  fi
  echo "$token"
}

register() {
  local token="$1"

  if ! docker ps --format '{{.Names}}' | grep -q "^${RUNNER_CONTAINER}$"; then
    err "Контейнер ${RUNNER_CONTAINER} не запущен. Сначала: make gitlab-up && make gitlab-wait"
    exit 1
  fi

  info "Регистрирую runner (token ${token:0:12}...)..."

  # GitLab 17+: register с --token (authentication token)
  # executor docker + docker.sock для сборки образов
  docker exec -i "${RUNNER_CONTAINER}" gitlab-runner register \
    --non-interactive \
    --url "${GITLAB_INTERNAL_URL}" \
    --token "${token}" \
    --executor "docker" \
    --docker-image "docker:24-dind" \
    --docker-privileged \
    --docker-volumes "/var/run/docker.sock:/var/run/docker.sock" \
    --docker-network-mode "chickchirick-shared-network" \
    --description "chickchirick-local-runner" \
    --tag-list "docker,local,chickchirick" \
    --run-untagged="true" \
    --locked="false"

  ok "Runner зарегистрирован"
  echo
  info "Проверить список:"
  echo "  docker exec ${RUNNER_CONTAINER} gitlab-runner list"
  echo
  info "В UI: ${GITLAB_URL}/admin/runners"
  echo
  # Проверка
  docker exec "${RUNNER_CONTAINER}" gitlab-runner verify 2>/dev/null || \
    warn "verify не прошёл — проверь, что token и URL верные"
}

main() {
  need_docker
  wait_gitlab

  local token=""
  if [[ "${1:-}" == "--token" && -n "${2:-}" ]]; then
    token="$2"
  elif [[ -n "${1:-}" && "${1:-}" != "--token" ]]; then
    token="$1"
  else
    token="$(get_token "")"
  fi

  register "$token"
}

main "$@"
