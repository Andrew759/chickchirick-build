# Makefile — обёртка над start-all.sh
# Использование: make up / make down / make status / make logs / make frontend
#
# Запускать из директории, где лежат Makefile и start-all.sh:
#   cd .../chickchirick-build/docker/dev
#   make up
#
# sudo обычно не нужен, если пользователь в группе docker.
# Если всё же используешь sudo — права на скрипт не важны (вызывается через bash).

.PHONY: up down status logs build frontend help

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

help:
	@bash $(SCRIPT) help
