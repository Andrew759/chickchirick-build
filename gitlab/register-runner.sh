#!/usr/bin/env bash
#
# register-runner.sh — регистрирует GitLab Runner (token glrt- из UI)
#
#   ./register-runner.sh
#   ./register-runner.sh --token glrt-XXXX
#

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUNNER_CONTAINER="chickchirick-gitlab-runner"

# Подтянуть .env (GITLAB_HOST, GITLAB_EXTERNAL_URL, ...)
if [[ -f "${SCRIPT_DIR}/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "${SCRIPT_DIR}/.env"
  set +a
fi

GITLAB_HOST="${GITLAB_HOST:-127.0.0.1}"
GITLAB_HTTP_PORT="${GITLAB_HTTP_PORT:-8929}"
GITLAB_URL="${GITLAB_EXTERNAL_URL:-http://${GITLAB_HOST}:${GITLAB_HTTP_PORT}}"
# Из контейнера runner: имя сервиса на docker-сети
GITLAB_INTERNAL_URL="${GITLAB_RUNNER_URL:-http://gitlab:${GITLAB_HTTP_PORT}}"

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
  local max=60 i=0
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
  err "GitLab не поднялся. URL: ${GITLAB_URL}"
  exit 1
}

trim_token() {
  local t="$1"
  t="${t#"${t%%[![:space:]]*}"}"
  t="${t%"${t##*[![:space:]]}"}"
  t="${t#\'}"; t="${t%\'}"
  t="${t#\"}"; t="${t%\"}"
  t="$(printf '%s' "$t" | tr -d '\r\n')"
  printf '%s' "$t"
}

get_token() {
  if [[ -n "${1:-}" ]]; then
    trim_token "$1"
    return
  fi

  local root_pass="${GITLAB_ROOT_PASSWORD:-changeme123456}"
  echo
  warn "Нужен runner authentication token (glrt-...)."
  echo
  echo "  1. Открой ${GITLAB_URL}"
  echo "  2. Войди как root / ${root_pass}"
  echo "  3. Admin → CI/CD → Runners → New instance runner"
  echo "  4. Tags задай в UI: docker, local, chickchirick"
  echo "  5. Create → скопируй token (glrt-...) без пробелов"
  echo
  read -r -p "Вставь runner token: " token
  token="$(trim_token "$token")"
  if [[ -z "$token" ]]; then
    err "Token пустой"
    exit 1
  fi
  printf '%s' "$token"
}

register() {
  local token
  token="$(trim_token "$1")"

  if [[ ! "$token" =~ ^glrt- ]]; then
    warn "Token не начинается с glrt- — для GitLab 16+ нужен authentication token из UI"
  fi

  if ! docker ps --format '{{.Names}}' | grep -q "^${RUNNER_CONTAINER}$"; then
    err "Контейнер ${RUNNER_CONTAINER} не запущен."
    err "  cd .../gitlab && docker compose up -d gitlab-runner"
    exit 1
  fi

  info "Проверяю доступность GitLab из runner..."
  local url="${GITLAB_INTERNAL_URL}"
  if ! docker exec "${RUNNER_CONTAINER}" sh -c "wget -q -O /dev/null --timeout=5 '${url}/-/health' 2>/dev/null || curl -fsS -o /dev/null --max-time 5 '${url}/-/health' 2>/dev/null"; then
    warn "${url} недоступен, пробую host.docker.internal..."
    url="http://host.docker.internal:${GITLAB_HTTP_PORT}"
    if ! docker exec "${RUNNER_CONTAINER}" sh -c "wget -q -O /dev/null --timeout=5 '${url}/-/health' 2>/dev/null || curl -fsS -o /dev/null --max-time 5 '${url}/-/health' 2>/dev/null"; then
      # последний шанс — IP/URL с хоста
      url="${GITLAB_URL}"
      warn "Пробую ${url}..."
      if ! docker exec "${RUNNER_CONTAINER}" sh -c "wget -q -O /dev/null --timeout=5 '${url}/-/health' 2>/dev/null || curl -fsS -o /dev/null --max-time 5 '${url}/-/health' 2>/dev/null"; then
        err "Runner не видит GitLab. Проверь сети и GITLAB_EXTERNAL_URL в .env"
        exit 1
      fi
    fi
  fi
  ok "GitLab доступен из runner: ${url}"

  info "Регистрирую runner (token ${token:0:12}...)"

  # GitLab 16+ authentication token: нельзя передавать --tag-list, --locked, --run-untagged
  # (они задаются в UI при создании runner)
  docker exec -i "${RUNNER_CONTAINER}" gitlab-runner register \
    --non-interactive \
    --url "${url}" \
    --token "${token}" \
    --executor "docker" \
    --docker-image "docker:24-dind" \
    --docker-privileged \
    --docker-volumes "/var/run/docker.sock:/var/run/docker.sock" \
    --docker-network-mode "chickchirick-shared-network" \
    --description "chickchirick-local-runner"

  ok "Runner зарегистрирован"
  echo
  info "Проверка:"
  docker exec "${RUNNER_CONTAINER}" gitlab-runner list || true
  docker exec "${RUNNER_CONTAINER}" gitlab-runner verify || warn "verify не прошёл — проверь token/URL в UI"
  echo
  info "UI: ${GITLAB_URL}/admin/runners"
}

main() {
  need_docker
  wait_gitlab

  local token=""
  if [[ "${1:-}" == "--token" && -n "${2:-}" ]]; then
    token="$(trim_token "$2")"
  elif [[ -n "${1:-}" && "${1:-}" != "--token" ]]; then
    token="$(trim_token "$1")"
  else
    token="$(get_token "")"
  fi

  if [[ -z "$token" ]]; then
    err "Token пустой"
    exit 1
  fi

  register "$token"
}

main "$@"
