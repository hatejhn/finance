#!/usr/bin/env bash
# Finance Tracker - reset the database.
# Stops every container, deletes the SQL Server data volume (and the
# Data Protection keys volume), then rebuilds and starts everything.
# Pass -y to skip the prompt.
set -euo pipefail

cd "$(dirname "$0")/.."

if [[ "${1:-}" != "-y" ]]; then
    echo "WARNING: this deletes all data in FinanceTrackerDb (the mssql-data volume)."
    echo "Everyone is signed out. The sample data is loaded again on start."
    read -r -p "Type yes to continue: " answer
    if [[ "$answer" != "yes" ]]; then
        echo "Cancelled. Nothing was changed."
        exit 0
    fi
fi

docker compose down -v && docker compose up -d --build

echo "Reset started. Follow the database setup with: docker compose logs -f db-init"
