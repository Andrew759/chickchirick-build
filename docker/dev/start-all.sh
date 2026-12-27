#!/usr/bin/env bash
#
# start-all.sh — поднимает все сервисы chickchirick одной командой
#
# Скрипт лежит в:
#   .../chickchirick-build/docker/dev/start-all.sh
#
# Проекты лежат рядом с chickchirick-build:
#   .../golang/
#     ├── chickchirick/
#     ├── chickchirick-auth/
#     ├── chickchirick-messages/
#     ├── chickchirick-files/
#     ├── chickchirick-frontend/
#     └── chickchirick-build/
#         └── docker/dev/   ← здесь этот скрипт
#
# Использование:
#   ./start-all.sh up
#   ./start-all.sh down
#   ./start-all.sh status
#   ./start-all.sh logs [svc]
#   ./start-all.sh build
#   ./start-all.sh frontend
#   ./start-all.sh gitlab-up | gitlab-down | gitlab-status | gitlab-register | gitlab-wait
#

set -euo pipefail

# Директория, где лежит сам скрипт
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Корень с проектами: поднимаемся из docker/dev → docker → chickchirick-build → golang
PROJECTS_ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"

# Корень chickchirick-build
BUILD_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
GITLAB_DIR="${BUILD_ROOT}/gitlab"

load_gitlab_env() {
  if [[ -f "${GITLAB_DIR}/.env" ]]; then
    set -a
    # shellcheck disable=SC1091
    source "${GITLAB_DIR}/.env"
    set +a
  fi
  GITLAB_HOST="${GITLAB_HOST:-127.0.0.1}"
  GITLAB_HTTP_PORT="${GITLAB_HTTP_PORT:-8929}"
  GITLAB_SSH_PORT="${GITLAB_SSH_PORT:-2424}"
  GITLAB_REGISTRY_PORT="${GITLAB_REGISTRY_PORT:-5050}"
  GITLAB_URL="${GITLAB_EXTERNAL_URL:-http://${GITLAB_HOST}:${GITLAB_HTTP_PORT}}"
  GITLAB_REGISTRY_URL="${GITLAB_REGISTRY_URL:-http://${GITLAB_HOST}:${GITLAB_REGISTRY_PORT}}"
}

NETWORK="chickchirick-shared-network"
ENV="dev"

# Имена сервисов → имена директорий относительно PROJECTS_ROOT
declare -A SERVICES=(
  [users]="chickchirick"
  [auth]="chickchirick-auth"
  [messages]="chickchirick-messages"
  [files]="chickchirick-files"
  [stickers]="chickchirick-stickers"
)

# Порядок запуска / остановки
SERVICE_ORDER=(users auth messages files stickers)

FRONTEND_DIR="chickchirick-frontend"

# Цвета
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
  if ! docker compose version &>/dev/null; then
    err "docker compose (v2) не найден"
    exit 1
  fi
}

ensure_network() {
  if ! docker network inspect "$NETWORK" &>/dev/null; then
    info "Создаю сеть $NETWORK"
    docker network create "$NETWORK"
    ok "Сеть создана"
  else
    ok "Сеть $NETWORK уже существует"
  fi
}

service_path() {
  local dir="$1"
  echo "${PROJECTS_ROOT}/${dir}"
}

prepare_env() {
  local dir="$1"
  local path
  path="$(service_path "$dir")"

  if [[ ! -d "$path" ]]; then
    err "Директория не найдена: $path"
    return 1
  fi

  if [[ -f "${path}/.env.dev" ]]; then
    if [[ ! -f "${path}/.env" ]] || ! cmp -s "${path}/.env.dev" "${path}/.env" 2>/dev/null; then
      cp "${path}/.env.dev" "${path}/.env"
      info "[$dir] скопировал .env.dev → .env"
    fi
  elif [[ ! -f "${path}/.env" ]]; then
    warn "[$dir] нет ни .env, ни .env.dev — сервис может не стартовать"
  fi
}

compose_cmd() {
  local dir="$1"
  shift
  local path
  path="$(service_path "$dir")"
  local base="${path}/docker-compose.yml"
  local override="${path}/build/dev/docker-compose.yml"

  if [[ ! -f "$base" ]]; then
    err "[$dir] нет docker-compose.yml"
    return 1
  fi
  if [[ ! -f "$override" ]]; then
    err "[$dir] нет build/dev/docker-compose.yml"
    return 1
  fi

  (cd "$path" && docker compose -f docker-compose.yml -f build/dev/docker-compose.yml "$@")
}

# ─── GitLab ─────────────────────────────────────────────────────────────────

gitlab_compose() {
  need_docker
  if [[ ! -f "${GITLAB_DIR}/docker-compose.yml" ]]; then
    err "Нет ${GITLAB_DIR}/docker-compose.yml"
    exit 1
  fi

  # Подготовка .env для GitLab
  if [[ ! -f "${GITLAB_DIR}/.env" ]]; then
    if [[ -f "${GITLAB_DIR}/.env.example" ]]; then
      cp "${GITLAB_DIR}/.env.example" "${GITLAB_DIR}/.env"
      info "Создал ${GITLAB_DIR}/.env из .env.example"
    fi
  fi

  (cd "${GITLAB_DIR}" && docker compose "$@")
}

cmd_gitlab_up() {
  need_docker
  ensure_network
  load_gitlab_env

  info "Поднимаю GitLab + GitLab Runner (--force-recreate)..."
  echo
  # Сначала только GitLab — без блокировки на healthy
  gitlab_compose up -d --remove-orphans --force-recreate gitlab
  # Runner можно поднять сразу: depends_on без condition: service_healthy
  gitlab_compose up -d --remove-orphans --force-recreate gitlab-runner || warn "Runner не поднялся — GitLab ещё стартует, это ок"

  echo
  ok "Контейнеры запущены (GitLab может ещё инициализироваться)"
  echo
  load_gitlab_env
  echo -e "  ${CYAN}GitLab UI:${NC}     ${GITLAB_URL}"
  echo -e "  ${CYAN}Registry:${NC}      ${GITLAB_REGISTRY_URL}"
  echo -e "  ${CYAN}SSH (git):${NC}     ssh://git@${GITLAB_HOST}:${GITLAB_SSH_PORT}"
  echo
  echo -e "  ${YELLOW}Первый старт 5–15 минут. Смотри логи:${NC}"
  echo "    docker logs -f chickchirick-gitlab"
  echo
  echo "  Когда готов:"
  echo "    ./start-all.sh gitlab-wait"
  echo "    ./start-all.sh gitlab-register"
  echo
  info "Статус: docker ps -a --filter name=chickchirick-gitlab"
}

cmd_gitlab_down() {
  need_docker
  info "Останавливаю GitLab + Runner..."
  gitlab_compose down --remove-orphans || true
  ok "GitLab остановлен"
}

cmd_gitlab_status() {
  need_docker
  echo
  docker ps --filter "name=chickchirick-gitlab" --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}" 2>/dev/null || true
  echo
  if docker ps --format '{{.Names}}' | grep -q '^chickchirick-gitlab$'; then
    local health
    health="$(docker inspect --format='{{if .State.Health}}{{.State.Health.Status}}{{else}}n/a{{end}}' chickchirick-gitlab 2>/dev/null || echo '?')"
    echo "  Health: ${health}"
  fi
  echo
}

cmd_gitlab_wait() {
  need_docker
  load_gitlab_env
  if [[ -x "${GITLAB_DIR}/wait-gitlab.sh" ]] || [[ -f "${GITLAB_DIR}/wait-gitlab.sh" ]]; then
    bash "${GITLAB_DIR}/wait-gitlab.sh"
  else
    # fallback inline
    info "Ожидание готовности GitLab..."
    local max=90 i=0
    while (( i < max )); do
      load_gitlab_env
      if curl -fsS -o /dev/null --max-time 3 "${GITLAB_URL}/-/health" 2>/dev/null; then
        ok "GitLab готов: ${GITLAB_URL}"
        return 0
      fi
      printf "\r  [%02d/%02d]   " "$i" "$max"
      sleep 5
      ((i++)) || true
    done
    echo
    err "Таймаут"
    exit 1
  fi
}

cmd_gitlab_register() {
  need_docker
  load_gitlab_env
  if [[ -x "${GITLAB_DIR}/register-runner.sh" ]] || [[ -f "${GITLAB_DIR}/register-runner.sh" ]]; then
    bash "${GITLAB_DIR}/register-runner.sh" "$@"
  else
    err "Нет ${GITLAB_DIR}/register-runner.sh"
    exit 1
  fi
}

cmd_gitlab_logs() {
  need_docker
  local target="${1:-gitlab}"
  case "$target" in
    gitlab|g)  docker logs -f --tail=100 chickchirick-gitlab ;;
    runner|r)  docker logs -f --tail=100 chickchirick-gitlab-runner ;;
    *)
      err "Используй: gitlab-logs [gitlab|runner]"
      exit 1
      ;;
  esac
}

cmd_gitlab_deploy_all() {
  load_gitlab_env
  if ! command -v go &>/dev/null || ! go version >/dev/null 2>&1; then
    err "Для gitlab-deploy-all нужен Go 1.20 или новее"
    return 1
  fi
  local token="${GITLAB_TOKEN:-${GITLAB_API_TOKEN:-}}"
  if [[ -z "$token" ]]; then
    if [[ ! -t 0 ]]; then
      err "Укажи GITLAB_TOKEN (access token с областью api)"
      return 1
    fi
    read -r -s -p "GitLab access token (api): " token
    printf '\n' >&2
    if [[ -z "$token" ]]; then
      err "GitLab token пуст"
      return 1
    fi
  fi
  # The Go tool uses only the standard library, no downloads are needed.
  (
    cd "${SCRIPT_DIR}/gitlab-deploy-all"
    local temp_dir
    temp_dir="$(mktemp -d)"
    trap 'rm -rf -- "$temp_dir"' EXIT
    GOWORK=off GOTOOLCHAIN=local go build -o "$temp_dir/gitlab-deploy-all" .
    GITLAB_URL="${GITLAB_URL}" GITLAB_TOKEN="$token" "$temp_dir/gitlab-deploy-all" "$@"
  )
}

# ─── Основные команды ───────────────────────────────────────────────────────

cmd_up() {
  need_docker
  info "PROJECTS_ROOT = ${PROJECTS_ROOT}"
  ensure_network

  info "Подготовка .env и запуск сервисов (окружение: $ENV)..."
  echo

  for name in "${SERVICE_ORDER[@]}"; do
    dir="${SERVICES[$name]}"
    echo -e "${CYAN}=== $name ($dir) ===${NC}"
    prepare_env "$dir" || continue
    compose_cmd "$dir" up -d --remove-orphans
    ok "$name запущен"
    echo
  done

  echo
  ok "Все бэкенды подняты."
  echo
  echo -e "  ${CYAN}Порты:${NC}"
  echo "    users     → http://127.0.0.1:8081  (nginx :81)"
  echo "    auth      → http://127.0.0.1:8082  (nginx :82)"
  echo "    messages  → http://127.0.0.1:8083  (nginx :83)"
  echo "    files     → http://127.0.0.1:8086  (nginx :84)"
  echo "    stickers  → http://127.0.0.1:8087  (nginx :87)"
  echo
  echo -e "  ${YELLOW}Фронтенд:${NC}"
  echo "    cd ${PROJECTS_ROOT}/${FRONTEND_DIR} && npm install && npm run dev"
  echo "    или:  ./start-all.sh frontend"
  echo
  echo -e "  ${YELLOW}GitLab / CI/CD:${NC}"
  echo "    ./start-all.sh gitlab-up"
  echo "    ./start-all.sh gitlab-wait"
  echo "    ./start-all.sh gitlab-register"
  echo
  echo -e "  Полезные команды:"
  echo "    ./start-all.sh status"
  echo "    ./start-all.sh logs"
  echo "    ./start-all.sh down"
}

cmd_down() {
  need_docker
  info "Останавливаю все сервисы..."
  echo

  for name in "${SERVICE_ORDER[@]}"; do
    dir="${SERVICES[$name]}"
    if [[ -d "$(service_path "$dir")" ]]; then
      echo -e "${CYAN}=== $name ===${NC}"
      compose_cmd "$dir" down --remove-orphans || warn "не удалось остановить $name"
    fi
  done

  ok "Готово"
  echo
  info "GitLab не тронут. Чтобы остановить: ./start-all.sh gitlab-down"
}

cmd_status() {
  need_docker
  echo
  docker ps --filter "network=$NETWORK" --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}" 2>/dev/null || \
    docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
  echo
}

cmd_logs() {
  need_docker
  local target="${1:-}"

  if [[ -n "$target" ]]; then
    if [[ -n "${SERVICES[$target]+x}" ]]; then
      dir="${SERVICES[$target]}"
      compose_cmd "$dir" logs -f --tail=100
    else
      err "Неизвестный сервис: $target (доступны: ${SERVICE_ORDER[*]})"
      exit 1
    fi
  else
    for name in "${SERVICE_ORDER[@]}"; do
      dir="${SERVICES[$name]}"
      if [[ -d "$(service_path "$dir")" ]]; then
        echo -e "${CYAN}=== logs: $name ===${NC}"
        compose_cmd "$dir" logs --tail=30 || true
        echo
      fi
    done
  fi
}

cmd_build() {
  need_docker
  ensure_network
  info "Пересборка образов..."
  echo

  for name in "${SERVICE_ORDER[@]}"; do
    dir="${SERVICES[$name]}"
    echo -e "${CYAN}=== build $name ===${NC}"
    prepare_env "$dir" || continue
    compose_cmd "$dir" build
    ok "$name собран"
    echo
  done
  ok "Сборка завершена"
}

cmd_frontend() {
  local path
  path="$(service_path "$FRONTEND_DIR")"

  if [[ ! -d "$path" ]]; then
    err "Нет директории $path"
    exit 1
  fi
  if [[ ! -f "${path}/package.json" ]]; then
    err "Нет package.json в $path"
    exit 1
  fi

  info "Запускаю фронтенд (Vite)..."
  cd "$path"
  if [[ ! -d node_modules ]]; then
    info "node_modules не найден — ставлю зависимости..."
    npm install
  fi
  npm run dev
}

usage() {
  cat <<EOF
Использование: $(basename "$0") <команда>

Скрипт:     ${SCRIPT_DIR}
Проекты:    ${PROJECTS_ROOT}
GitLab:     ${GITLAB_DIR}

Команды (бэкенды):
  up              Создать сеть, поднять все бэкенды (dev) в фоне
  down            Остановить все бэкенды (GitLab не трогает)
  status          Показать статус контейнеров
  logs [svc]      Логи (все или users|auth|messages|files|stickers)
  build           Пересобрать образы
  frontend        Запустить Vite-фронтенд в текущем терминале

Команды (GitLab + CI/CD):
  gitlab-up       Поднять GitLab CE + GitLab Runner
  gitlab-down     Остановить GitLab и Runner
  gitlab-status   Статус контейнеров GitLab
  gitlab-wait     Дождаться готовности GitLab и показать root-пароль
  gitlab-register Зарегистрировать Runner (после gitlab-wait)
  gitlab-deploy-all  Сборка и деплой всех проектов через GitLab CI/CD
  gitlab-logs [gitlab|runner]
                  Логи GitLab или Runner

Примеры:
  ./start-all.sh up
  ./start-all.sh logs auth
  ./start-all.sh frontend
  ./start-all.sh gitlab-up && ./start-all.sh gitlab-wait
  ./start-all.sh gitlab-register
EOF
}

main() {
  local cmd="${1:-}"
  shift || true

  case "$cmd" in
    up)               cmd_up "$@" ;;
    down)             cmd_down "$@" ;;
    status)           cmd_status "$@" ;;
    logs)             cmd_logs "$@" ;;
    build)            cmd_build "$@" ;;
    frontend)         cmd_frontend "$@" ;;
    gitlab-up)        cmd_gitlab_up "$@" ;;
    gitlab-down)      cmd_gitlab_down "$@" ;;
    gitlab-status)    cmd_gitlab_status "$@" ;;
    gitlab-wait)      cmd_gitlab_wait "$@" ;;
    gitlab-register)  cmd_gitlab_register "$@" ;;
    gitlab-logs)      cmd_gitlab_logs "$@" ;;
    gitlab-deploy-all) cmd_gitlab_deploy_all "$@" ;;
    -h|--help|help|"") usage ;;
    *)
      err "Неизвестная команда: $cmd"
      usage
      exit 1
      ;;
  esac
}

main "$@"
