-- =====================================================================
-- FOOD-109. Пользователь inspector. Запускать ПОСЛЕ создания/восстановления схемы.
-- (роли не входят в pg_dump -n, поэтому скрипт применяется отдельно)
-- =====================================================================
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'inspector') THEN
        CREATE ROLE inspector LOGIN PASSWORD 'NetoSQL2025';
    ELSE
        ALTER ROLE inspector LOGIN PASSWORD 'NetoSQL2025';
    END IF;
END $$;

DO $$
BEGIN
    EXECUTE format('GRANT CONNECT, TEMPORARY ON DATABASE %I TO inspector', current_database());
END $$;

GRANT ALL PRIVILEGES ON SCHEMA tarasyuk_food TO inspector;
GRANT ALL ON ALL TABLES    IN SCHEMA tarasyuk_food TO inspector;
GRANT ALL ON ALL SEQUENCES IN SCHEMA tarasyuk_food TO inspector;
GRANT ALL ON ALL ROUTINES  IN SCHEMA tarasyuk_food TO inspector;
ALTER DEFAULT PRIVILEGES IN SCHEMA tarasyuk_food GRANT ALL ON TABLES    TO inspector;
ALTER DEFAULT PRIVILEGES IN SCHEMA tarasyuk_food GRANT ALL ON SEQUENCES TO inspector;
ALTER DEFAULT PRIVILEGES IN SCHEMA tarasyuk_food GRANT ALL ON ROUTINES  TO inspector;

-- uuid_generate_v4 живёт в exts
GRANT USAGE ON SCHEMA exts TO inspector;

-- каталоги: у PUBLIC доступ есть по умолчанию; выдаём явно, чтобы убедиться, что не отозван
GRANT USAGE ON SCHEMA information_schema, pg_catalog TO inspector;
