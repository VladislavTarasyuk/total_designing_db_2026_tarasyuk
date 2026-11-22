#!/usr/bin/env bash
# Сборка БД с нуля и резервной копии (FOOD-110).
# Использование: SURNAME=tarasyuk PGUSER=postgres ./db/make_backup.sh
# Требуется: в целевом сервере уже есть схема exts с расширением uuid-ossp (BR-13.3).
set -euo pipefail
SURNAME="${SURNAME:-tarasyuk}"
DB="foodexpress_build"
cd "$(dirname "$0")"

dropdb --if-exists "$DB"
createdb "$DB"
psql -d "$DB" -v ON_ERROR_STOP=1 -c 'CREATE SCHEMA IF NOT EXISTS exts; CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA exts;'
for f in schema/01_schema.sql schema/02_triggers.sql schema/03_procedures.sql schema/04_report_objects.sql; do
  psql -d "$DB" -v ON_ERROR_STOP=1 -f "$f"
done
# Бэкап: только схема ${SURNAME}_food, custom-формат, без владельцев/прав
pg_dump -d "$DB" -Fc -n "${SURNAME}_food" --no-owner --no-privileges -f "foodexpress_${SURNAME}.backup"
echo "Готово: db/foodexpress_${SURNAME}.backup"
