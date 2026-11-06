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
#

set -euo pipefail

# Директория, где лежит сам скрипт
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Корень с проектами: поднимаемся из docker/dev → docker → chickchirick-build → golang
PROJECTS_ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"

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

Команды:
  up          Создать сеть, поднять все бэкенды (dev) в фоне
  down        Остановить все бэкенды
  status      Показать статус контейнеров
  logs [svc]  Логи (все или users|auth|messages|files|stickers)
  build       Пересобрать образы
  frontend    Запустить Vite-фронтенд в текущем терминале

Примеры:
  ./start-all.sh up
  ./start-all.sh logs auth
  ./start-all.sh frontend
EOF
}

main() {
  local cmd="${1:-}"
  shift || true

  case "$cmd" in
    up)        cmd_up "$@" ;;
    down)      cmd_down "$@" ;;
    status)    cmd_status "$@" ;;
    logs)      cmd_logs "$@" ;;
    build)     cmd_build "$@" ;;
    frontend)  cmd_frontend "$@" ;;
    -h|--help|help|"") usage ;;
    *)
      err "Неизвестная команда: $cmd"
      usage
      exit 1
      ;;
  esac
}

main "$@"
