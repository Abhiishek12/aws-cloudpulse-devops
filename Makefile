.PHONY: up down build logs ps test lint deploy rollback status backup

up:
	docker compose up -d --build

down:
	docker compose --profile green down

build:
	docker compose build

logs:
	docker compose logs -f --tail=100

ps:
	docker compose --profile green ps

test:
	cd api && pytest -v

lint:
	shellcheck scripts/*.sh

deploy:
	./scripts/deploy.sh deploy main

rollback:
	./scripts/deploy.sh rollback

status:
	./scripts/deploy.sh status

backup:
	./scripts/backup-to-s3.sh
