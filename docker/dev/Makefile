# Makefile — обёртка над start-all.sh
# Использование: make up / make down / make status / make logs / make frontend
#                make gitlab-up / make gitlab-wait / make gitlab-register
#
# Запускать из директории, где лежат Makefile и start-all.sh:
#   cd .../chickchirick-build/docker/dev
#   make up
#
# sudo обычно не нужен, если пользователь в группе docker.
# Если всё же используешь sudo — права на скрипт не важны (вызывается через bash).

.PHONY: up down status logs build frontend help \
        gitlab-up gitlab-down gitlab-status gitlab-wait gitlab-register gitlab-logs gitlab-deploy-all

SCRIPT := start-all.sh

up:
	@bash $(SCRIPT) up

down:
	@bash $(SCRIPT) down

status:
	@bash $(SCRIPT) status

logs:
	@bash $(SCRIPT) logs $(svc)

build:
	@bash $(SCRIPT) build

frontend:
	@bash $(SCRIPT) frontend

# ─── GitLab + CI/CD ─────────────────────────────────────────────────────────

gitlab-up:
	@bash $(SCRIPT) gitlab-up

gitlab-down:
	@bash $(SCRIPT) gitlab-down

gitlab-status:
	@bash $(SCRIPT) gitlab-status

gitlab-wait:
	@bash $(SCRIPT) gitlab-wait

gitlab-register:
	@bash $(SCRIPT) gitlab-register $(token)

gitlab-logs:
	@bash $(SCRIPT) gitlab-logs $(svc)

gitlab-deploy-all:
	@bash $(SCRIPT) gitlab-deploy-all

help:
	@bash $(SCRIPT) help
