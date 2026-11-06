# GitLab + CI/CD для chickchirick

Локальный GitLab CE и GitLab Runner, интегрированные в `chickchirick-build`.

## Быстрый старт

Из `chickchirick-build/docker/dev`:

```bash
# 1. Поднять GitLab + Runner
make gitlab-up
# или: ./start-all.sh gitlab-up

# 2. Дождаться готовности (первый старт 3–8 минут)
make gitlab-wait

# 3. Зарегистрировать Runner
make gitlab-register
# откроется подсказка: зайди в UI, создай instance runner, вставь token
```

После этого:

| Что              | URL / команда                          |
|------------------|----------------------------------------|
| GitLab UI        | http://localhost:8929                  |
| Login            | `root` / пароль из `gitlab-wait`       |
| SSH (git)        | `ssh://git@localhost:2424`             |
| Container Registry | http://localhost:5050                |

## Команды

| Команда | Описание |
|---------|----------|
| `make gitlab-up` | Поднять GitLab + Runner |
| `make gitlab-down` | Остановить |
| `make gitlab-status` | Статус контейнеров |
| `make gitlab-wait` | Ждать health + показать root-пароль |
| `make gitlab-register` | Зарегистрировать Runner |
| `make gitlab-logs svc=gitlab` | Логи GitLab |
| `make gitlab-logs svc=runner` | Логи Runner |

То же самое через `./start-all.sh gitlab-...`.

## Конфигурация

- `gitlab/docker-compose.yml` — сервисы GitLab CE и Runner
- `gitlab/.env.example` → копируется в `.env` при первом `gitlab-up`
- Пароль root: `GITLAB_ROOT_PASSWORD` (по умолчанию `changeme123456`)

## Регистрация Runner

1. Открой http://localhost:8929 → войди как `root`
2. **Admin Area → CI/CD → Runners → Create instance runner**
3. Скопируй token (`glrt-...`)
4. `make gitlab-register` и вставь token  
   или: `./register-runner.sh --token glrt-XXXX`

Runner использует executor `docker`, сеть `chickchirick-shared-network`, теги: `docker,local,chickchirick`.

## Пример `.gitlab-ci.yml` для сервиса

Положи в корень репозитория (например `chickchirick/`):

```yaml
stages:
  - build
  - test

variables:
  DOCKER_DRIVER: overlay2

build:
  stage: build
  tags:
    - docker
    - local
  image: golang:1.23-alpine
  script:
    - go build -o bin/app ./cmd/...
  artifacts:
    paths:
      - bin/

test:
  stage: test
  tags:
    - docker
    - local
  image: golang:1.23-alpine
  script:
    - go test ./...
```

## Примечания

- GitLab **не** поднимается вместе с `make up` — только явно через `gitlab-up` (тяжёлый сервис).
- Данные хранятся в Docker volumes: `gitlab_config`, `gitlab_data`, `gitlab_logs`, `gitlab_runner_*`.
- Чтобы полностью сбросить: `make gitlab-down` + `docker volume rm` соответствующих volume.
- Порты: **8929** (HTTP), **2424** (SSH), **5050** (Registry).
