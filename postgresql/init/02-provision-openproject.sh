#!/bin/bash
set -e

DB_USER=$(cat /run/secrets/PG_OPENPROJECT_USER)
DB_PASS=$(cat /run/secrets/PG_OPENPROJECT_PASSWORD)
DB_NAME=openproject

psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
  -v op_user="$DB_USER" -v op_pass="$DB_PASS" -v op_db="$DB_NAME" <<'SQL'
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'op_user', :'op_pass')
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'op_user')
\gexec

SELECT format('CREATE DATABASE %I OWNER %I', :'op_db', :'op_user')
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'op_db')
\gexec
SQL
