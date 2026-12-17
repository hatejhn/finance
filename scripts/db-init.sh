#!/usr/bin/env bash
# Finance Tracker - database setup.
# Runs inside the db-init container. Waits until Microsoft SQL Server accepts
# connections, then runs database/01..05 in order. Every script is safe to
# run more than once. Exits non-zero on the first failure.
set -euo pipefail

SQLCMD=/opt/mssql-tools18/bin/sqlcmd
SERVER="${DB_HOST:-db}"
SCRIPTS_DIR="${SCRIPTS_DIR:-/database}"
TIMEOUT_SECONDS="${DB_WAIT_TIMEOUT:-120}"

if [[ -z "${MSSQL_SA_PASSWORD:-}" ]]; then
    echo "[db-init] ERROR: MSSQL_SA_PASSWORD is not set. Copy .env.example to .env." >&2
    exit 1
fi

if [[ ! -x "$SQLCMD" ]]; then
    echo "[db-init] ERROR: sqlcmd not found at $SQLCMD." >&2
    exit 1
fi

run_sqlcmd() {
    "$SQLCMD" -S "$SERVER" -U sa -P "$MSSQL_SA_PASSWORD" -C -b "$@"
}

echo "[db-init] Waiting for SQL Server at $SERVER (up to ${TIMEOUT_SECONDS}s)..."
elapsed=0
until run_sqlcmd -l 5 -Q "SELECT 1" -o /dev/null >/dev/null 2>&1; do
    if (( elapsed >= TIMEOUT_SECONDS )); then
        echo "[db-init] ERROR: SQL Server did not accept connections within ${TIMEOUT_SECONDS}s." >&2
        echo "[db-init] Check the server log: docker compose logs db" >&2
        exit 1
    fi
    sleep 3
    elapsed=$(( elapsed + 3 ))
    echo "[db-init] Still waiting (${elapsed}s)..."
done
echo "[db-init] SQL Server is ready."

scripts=(
    01_create_database.sql
    02_tables.sql
    03_views.sql
    04_procedures.sql
    05_seed.sql
)

for name in "${scripts[@]}"; do
    file="$SCRIPTS_DIR/$name"
    if [[ ! -f "$file" ]]; then
        echo "[db-init] ERROR: $file not found." >&2
        exit 1
    fi
    echo "[db-init] Running $name..."
    if ! run_sqlcmd -i "$file"; then
        echo "[db-init] ERROR: $name failed. See the messages above." >&2
        exit 1
    fi
    echo "[db-init] $name done."
done

echo "[db-init] Database is ready."
