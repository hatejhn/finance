# Finance Tracker - shortcuts for Docker Compose.
# Run "make help" to see the targets.

SQLCMD   := /opt/mssql-tools18/bin/sqlcmd
DB_EXEC  := docker compose exec db
BACKUPS  := backups

.PHONY: help up down logs reset sql test-db demo security backup

help:
	@echo "make up       Build and start db, db-init and web"
	@echo "make down     Stop the containers (data is kept)"
	@echo "make logs     Follow the logs of all services"
	@echo "make reset    Delete the database volume and start again (asks first)"
	@echo "make sql      Open a sqlcmd shell inside the db container"
	@echo "make test-db  Run database/tests.sql"
	@echo "make demo     Run database/sp_demo.sql (walkthrough for the defense; changes nothing)"
	@echo "make security APP_DB_PASSWORD=...  Create the least-privilege app login (database/security.sql)"
	@echo "make backup   Run database/backup.sql and copy the files to ./$(BACKUPS)"

up:
	docker compose up -d --build
	@echo "Open http://localhost:8080, or your APP_PORT from .env (first start takes 1-2 minutes)."

down:
	docker compose down

logs:
	docker compose logs -f

reset:
	bash scripts/reset-db.sh

sql:
	$(DB_EXEC) bash -c '$(SQLCMD) -S localhost -U sa -P "$$MSSQL_SA_PASSWORD" -C -d FinanceTrackerDb'

test-db:
	@if [ ! -f database/tests.sql ]; then echo "database/tests.sql not found."; exit 1; fi
	docker compose cp database/tests.sql db:/tmp/tests.sql
	$(DB_EXEC) bash -c '$(SQLCMD) -S localhost -U sa -P "$$MSSQL_SA_PASSWORD" -C -b -d FinanceTrackerDb -i /tmp/tests.sql'

demo:
	docker compose cp database/sp_demo.sql db:/tmp/sp_demo.sql
	$(DB_EXEC) bash -c '$(SQLCMD) -S localhost -U sa -P "$$MSSQL_SA_PASSWORD" -C -b -W -d FinanceTrackerDb -i /tmp/sp_demo.sql'

security:
	@if [ -z "$(APP_DB_PASSWORD)" ]; then echo 'Usage: make security APP_DB_PASSWORD="Str0ng#Pass"'; exit 1; fi
	docker compose cp database/security.sql db:/tmp/security.sql
	$(DB_EXEC) bash -c '$(SQLCMD) -S localhost -U sa -P "$$MSSQL_SA_PASSWORD" -C -b -v AppPassword="$(APP_DB_PASSWORD)" -i /tmp/security.sql'

backup:
	@if [ ! -f database/backup.sql ]; then echo "database/backup.sql not found."; exit 1; fi
	docker compose cp database/backup.sql db:/tmp/backup.sql
	$(DB_EXEC) bash -c 'mkdir -p /var/opt/mssql/backup && $(SQLCMD) -S localhost -U sa -P "$$MSSQL_SA_PASSWORD" -C -b -v BackupDir="/var/opt/mssql/backup" -i /tmp/backup.sql'
	mkdir -p $(BACKUPS)
	docker compose cp db:/var/opt/mssql/backup/. $(BACKUPS)/
	@echo "Backup files copied to ./$(BACKUPS)"
