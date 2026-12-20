-- =====================================================================
-- FOOD-109. Пользователь inspector. Запускать ПОСЛЕ создания/восстановления схемы.
-- (роли не входят в pg_dump -n, поэтому скрипт применяется отдельно)
--
-- * Роль создаётся только если её нет. Если inspector уже существует, его пароль и атрибуты НЕ меняются.
-- * Права выдаются только на объекты схемы tarasyuk_food и только те, что нужны для работы процедур.
--   ALTER DEFAULT PRIVILEGES и права на базу не выдаются: что будет создано позже, inspector не получает.
-- * Хэш пароля клиента (client.password) — чувствительные данные: inspector его читать не может
--   (SELECT только по остальным столбцам client). Вставка пароля процедурой insert_test_data работает.
-- =====================================================================
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'inspector') THEN
        CREATE ROLE inspector LOGIN PASSWORD 'NetoSQL2025';
    ELSE
        RAISE NOTICE 'Роль inspector уже существует: пароль и атрибуты не изменены';
    END IF;
END $$;

GRANT ALL PRIVILEGES ON SCHEMA tarasyuk_food TO inspector;
GRANT USAGE ON SCHEMA exts TO inspector;                                   -- uuid_generate_v4()
GRANT USAGE ON SCHEMA information_schema, pg_catalog TO inspector;         -- по умолчанию есть у PUBLIC; выдано явно

-- данные: DML и TRUNCATE (erase_test_data) на все таблицы схемы
GRANT SELECT, INSERT, UPDATE, DELETE, TRUNCATE ON ALL TABLES IN SCHEMA tarasyuk_food TO inspector;
-- у client читать пароль нельзя: заменяем табличный SELECT на столбцовый
REVOKE SELECT ON tarasyuk_food.client FROM inspector;
GRANT SELECT (client_id, login, phone_number) ON tarasyuk_food.client TO inspector;

-- вызов процедур, функций и чтение представления
GRANT EXECUTE ON ALL ROUTINES IN SCHEMA tarasyuk_food TO inspector;
