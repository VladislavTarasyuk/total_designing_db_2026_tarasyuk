-- =====================================================================
-- FOOD-102 insert_test_data, FOOD-103 erase_test_data,
-- FOOD-104 add_product, FOOD-107 courier_salary
-- =====================================================================
SET search_path = tarasyuk_food, exts, public;

-- ---------------------------------------------------------------------
-- FOOD-103. Очистка всех данных (типы, функции, триггеры, представления не трогаем)
-- Один TRUNCATE по всем таблицам сразу -> порядок FK не важен, повторный вызов безопасен.
-- Последовательность test_data_seq не сбрасывается (не мешает, сохраняет уникальность).
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE erase_test_data()
LANGUAGE plpgsql SET search_path = tarasyuk_food, exts, public AS $$
BEGIN
    TRUNCATE TABLE review, payment, order_structure, "order", product,
                   client_address, courier_pay, courier, restaurant,
                   client, product_category, address;
END $$;

-- ---------------------------------------------------------------------
-- FOOD-104. Добавление блюда
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE add_product(
    p_restaurant_id       uuid,
    p_product_category_id uuid,
    p_name                varchar,
    p_price               numeric,
    p_description         text,
    p_photo_url           varchar        DEFAULT NULL,
    p_rating              numeric        DEFAULT NULL,
    p_status              product_status DEFAULT 'доступно'
)
LANGUAGE plpgsql SET search_path = tarasyuk_food, exts, public AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM restaurant WHERE restaurant_id = p_restaurant_id) THEN
        RAISE EXCEPTION 'Ресторан % не существует', p_restaurant_id
            USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM product_category WHERE product_category_id = p_product_category_id) THEN
        RAISE EXCEPTION 'Категория блюд % не существует', p_product_category_id
            USING ERRCODE = 'foreign_key_violation';
    END IF;

    BEGIN
        INSERT INTO product (product_id, restaurant_id, product_category_id, name, price,
                             description, photo_url, rating, status)
        VALUES (exts.uuid_generate_v4(), p_restaurant_id, p_product_category_id, p_name, p_price,
                p_description, p_photo_url, p_rating, p_status);
    EXCEPTION
        WHEN check_violation THEN
            RAISE EXCEPTION 'Недопустимые значения блюда (цена должна быть >= 0, рейтинг 0..5): %', SQLERRM
                USING ERRCODE = 'check_violation';
        WHEN not_null_violation THEN
            RAISE EXCEPTION 'Обязательное поле блюда не заполнено: %', SQLERRM
                USING ERRCODE = 'not_null_violation';
        WHEN numeric_value_out_of_range OR string_data_right_truncation THEN
            RAISE EXCEPTION 'Значение не помещается в поле: %', SQLERRM;
    END;
END $$;

-- ---------------------------------------------------------------------
-- FOOD-107. Зарплата курьеров за ТЕКУЩИЙ месяц (BR-10.x)
-- Месяц доставки определяется по order.delivered_at.
-- Идемпотентна: повторный вызов обновляет запись, а не дублирует; coefficient_used
-- остаётся тем, что был зафиксирован при первом вызове.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE courier_salary()
LANGUAGE plpgsql SET search_path = tarasyuk_food, exts, public AS $$
DECLARE
    v_ms date := date_trunc('month', now())::date;
    v_me date := (date_trunc('month', now()) + interval '1 month')::date;
    v_year  int := extract(year  FROM now())::int;
    v_month int := extract(month FROM now())::int;
BEGIN
    -- 1) запись есть у каждого курьера (в т.ч. уволенного, BR-10.6); коэффициент фиксируем «как был»
    INSERT INTO courier_pay (courier_id, year, month, amount, coefficient_used)
    SELECT c.courier_id, v_year, v_month, 0, c.coefficient
      FROM courier c
    ON CONFLICT (courier_id, year, month) DO NOTHING;

    -- 2) сумма = применённый коэффициент * сумма комиссий доставленных заказов месяца
    UPDATE courier_pay cp
       SET amount = round(cp.coefficient_used * COALESCE(s.comm, 0), 2)
      FROM (SELECT c.courier_id, sum(o.commission) AS comm
              FROM courier c
              LEFT JOIN "order" o
                     ON o.courier_id = c.courier_id
                    AND o.status = 'доставлен'
                    AND o.delivered_at >= v_ms AND o.delivered_at < v_me
             GROUP BY c.courier_id) s
     WHERE cp.courier_id = s.courier_id AND cp.year = v_year AND cp.month = v_month;

    -- 3) новый коэффициент на следующий месяц; уволенным не меняем (BR-10.6)
    UPDATE courier c
       SET coefficient = CASE WHEN s.cnt <= 150 THEN 0.1
                              WHEN s.cnt <= 250 THEN 0.2
                              WHEN s.cnt <= 500 THEN 0.3
                              ELSE 0.5 END
      FROM (SELECT c2.courier_id, count(o.order_id) AS cnt
              FROM courier c2
              LEFT JOIN "order" o
                     ON o.courier_id = c2.courier_id
                    AND o.status = 'доставлен'
                    AND o.delivered_at >= v_ms AND o.delivered_at < v_me
             GROUP BY c2.courier_id) s
     WHERE c.courier_id = s.courier_id
       AND c.status <> 'уволен';
END $$;

-- ---------------------------------------------------------------------
-- FOOD-102. Генератор тестовых данных
-- Можно вызывать многократно без очистки: уникальные значения берутся из test_data_seq.
-- Распределение — BR-11.7. Окно дат — 6 календарных месяцев (текущий + 5 предыдущих).
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE insert_test_data(value int)
LANGUAGE plpgsql SET search_path = tarasyuk_food, exts, public AS $$
DECLARE
    v_clients   uuid[];
    v_couriers  uuid[];
    v_cats      uuid[];
    v_rests     uuid[];
    v_rest_addr uuid[];
    v_cli_addr  uuid[];
    v_ws        date := (date_trunc('month', now()) - interval '5 months')::date;  -- начало окна
    v_ms        date;
    v_me        date;
    v_k         int;
    v_streets   text[] := ARRAY['Ленина','Мира','Гагарина','Советская','Пушкина','Садовая',
                                'Центральная','Школьная','Лесная','Молодёжная'];
    v_surnames  text[] := ARRAY['Иванов','Петров','Сидоров','Смирнов','Кузнецов','Попов','Васильев','Соколов'];
    v_names     text[] := ARRAY['Алексей','Дмитрий','Иван','Сергей','Андрей','Михаил','Николай','Павел'];
    v_patr      text[] := ARRAY['Александрович','Дмитриевич','Иванович','Сергеевич','Андреевич','Михайлович'];
BEGIN
    IF value IS NULL OR value < 1 THEN
        RAISE EXCEPTION 'Параметр value должен быть >= 1';
    END IF;

    -- ---- client: value строк (BR-2.3: пароль = md5(random()::text)) ----
    WITH ins AS (
        INSERT INTO client (login, password, phone)
        SELECT 'user_' || s.n, md5(random()::text), '+7' || lpad(s.n::text, 10, '0')
          FROM (SELECT nextval('test_data_seq') AS n FROM generate_series(1, value)) s
        RETURNING client_id)
    SELECT array_agg(client_id) INTO v_clients FROM ins;

    -- ---- courier: value строк; первый — гарантированно работающий с первого дня окна (BR-6.6) ----
    WITH base AS (
        SELECT nextval('test_data_seq') AS n, g,
               CASE WHEN g = 1 THEN 'свободен'::courier_status
                    ELSE (enum_range(NULL::courier_status))[1 + floor(random() * 4)::int] END AS st,
               CASE WHEN g = 1 THEN 0 ELSE floor(random() * 20)::int END AS hire_off
          FROM generate_series(1, value) g),
    ins AS (
        INSERT INTO courier (full_name, phone, status, hired_at, fired_at, coefficient)
        SELECT v_surnames[1 + floor(random() * 8)::int] || ' ' ||
               v_names[1 + floor(random() * 8)::int]    || ' ' ||
               v_patr[1 + floor(random() * 6)::int],
               '+7' || lpad(b.n::text, 10, '0'),
               b.st,
               v_ws + b.hire_off,
               CASE WHEN b.st = 'уволен'
                    THEN v_ws + b.hire_off + 30
                         + floor(random() * greatest(1, current_date - (v_ws + b.hire_off) - 30))::int
               END,
               0.1
          FROM base b
        RETURNING courier_id)
    SELECT array_agg(courier_id) INTO v_couriers FROM ins;

    -- ---- product_category: value строк ----
    WITH ins AS (
        INSERT INTO product_category (name)
        SELECT 'Категория ' || s.n
          FROM (SELECT nextval('test_data_seq') AS n FROM generate_series(1, value)) s
        RETURNING product_category_id)
    SELECT array_agg(product_category_id) INTO v_cats FROM ins;

    -- ---- address: value под рестораны + value*4 под клиентов (всего value*5) ----
    WITH ins AS (
        INSERT INTO address (street, house)
        SELECT v_streets[1 + floor(random() * 10)::int], s.n::text
          FROM (SELECT nextval('test_data_seq') AS n FROM generate_series(1, value)) s
        RETURNING address_id)
    SELECT array_agg(address_id) INTO v_rest_addr FROM ins;

    WITH ins AS (
        INSERT INTO address (street, house, apartment)
        SELECT v_streets[1 + floor(random() * 10)::int], s.n::text,
               CASE WHEN random() < 0.7 THEN (1 + floor(random() * 200))::int::text END   -- BR-3.2: бывает NULL
          FROM (SELECT nextval('test_data_seq') AS n FROM generate_series(1, value * 4)) s
        RETURNING address_id)
    SELECT array_agg(address_id) INTO v_cli_addr FROM ins;

    -- ---- restaurant: value строк, по одному адресу на ресторан (BR-3.3) ----
    WITH ins AS (
        INSERT INTO restaurant (name, description, requisites, status, open_time, close_time, address_id)
        SELECT 'Ресторан ' || s.n,
               'Описание ресторана ' || s.n,
               'ИНН ' || lpad(floor(random() * 1e10)::bigint::text, 10, '0') ||
               ', ОГРН ' || lpad(floor(random() * 1e13)::bigint::text, 13, '0'),
               (enum_range(NULL::restaurant_status))[1 + floor(random() * 2)::int],
               time '07:00' + floor(random() * 4) * interval '1 hour',
               time '20:00' + floor(random() * 4) * interval '1 hour',
               v_rest_addr[s.g]
          FROM (SELECT nextval('test_data_seq') AS n, g FROM generate_series(1, value) g) s
        RETURNING restaurant_id)
    SELECT array_agg(restaurant_id) INTO v_rests FROM ins;

    -- ---- client_address: каждому клиенту 4 своих адреса + 1 общий с соседом (BR-2.4) ----
    INSERT INTO client_address (client_id, address_id)
    SELECT v_clients[g], v_cli_addr[(g - 1) * 4 + k]
      FROM generate_series(1, value) g CROSS JOIN generate_series(1, 4) k;

    INSERT INTO client_address (client_id, address_id)
    SELECT v_clients[g], v_cli_addr[(g % value) * 4 + 1]
      FROM generate_series(1, value) g
    ON CONFLICT DO NOTHING;

    -- ---- product: value*5 строк, по 5 на ресторан ----
    INSERT INTO product (name, price, description, photo_url, status, restaurant_id, product_category_id)
    SELECT 'Блюдо ' || s.n,
           round((300 + random() * 2700)::numeric, 2),
           'Описание блюда ' || s.n,
           CASE WHEN random() < 0.5 THEN 'https://img.foodexpress.example/' || md5(s.n::text) || '.jpg' END,
           (enum_range(NULL::product_status))[1 + floor(random() * 3)::int],
           v_rests[((s.g - 1) % value) + 1],
           v_cats[1 + floor(random() * array_length(v_cats, 1))::int]
      FROM (SELECT nextval('test_data_seq') AS n, g FROM generate_series(1, value * 5) g) s;

    -- ---- order + order_structure + payment: value*5 заказов, по одной оплате на заказ ----
    DROP TABLE IF EXISTS pg_temp.tmp_td_orders;
    DROP TABLE IF EXISTS pg_temp.tmp_td_items;
    CREATE TEMP TABLE tmp_td_orders (
        order_id uuid, client_id uuid, restaurant_id uuid, courier_id uuid, address_id uuid,
        status order_status, created_at timestamp, delivered_at timestamp) ON COMMIT DROP;
    CREATE TEMP TABLE tmp_td_items (
        order_id uuid, product_id uuid, price numeric, quantity numeric) ON COMMIT DROP;

    INSERT INTO tmp_td_orders
    SELECT b.order_id, b.client_id, b.restaurant_id,
           -- курьер, работавший на момент заказа
           (SELECT c.courier_id FROM courier c
             WHERE c.courier_id = ANY (v_couriers)
               AND c.hired_at <= b.created_at::date
               AND (c.fired_at IS NULL OR c.fired_at > (b.created_at + interval '3 hours')::date)
             ORDER BY random() LIMIT 1),
           -- адрес доставки — один из адресов этого клиента (BR-7.4)
           (SELECT ca.address_id FROM client_address ca
             WHERE ca.client_id = b.client_id ORDER BY random() LIMIT 1),
           b.status, b.created_at,
           CASE WHEN b.status = 'доставлен'
                THEN b.created_at + interval '20 minutes' + random() * interval '60 minutes' END
      FROM (SELECT exts.uuid_generate_v4()                                   AS order_id,
                   v_clients[1 + floor(random() * value)::int]               AS client_id,
                   v_rests[1 + floor(random() * value)::int]                 AS restaurant_id,
                   CASE WHEN random() < 0.6 THEN 'доставлен'::order_status
                        ELSE (enum_range(NULL::order_status))[1 + floor(random() * 5)::int] END AS status,
                   v_ws::timestamp
                     + random() * (now()::timestamp - interval '3 hours' - v_ws::timestamp) AS created_at
              FROM generate_series(1, value * 5)) b;

    -- 1–3 разных блюда ресторана; первое количество подбирается так, чтобы сумма >= 1000 (BR-1.8)
    INSERT INTO tmp_td_items
    SELECT s.order_id, s.product_id, s.price,
           CASE WHEN s.rn = 1 THEN ceil(1000 / s.price) + floor(random() * 2)
                ELSE 1 + floor(random() * 3) END
      FROM (SELECT t.order_id, p.product_id, p.price,
                   row_number() OVER (PARTITION BY t.order_id ORDER BY p.rnd) AS rn
              FROM tmp_td_orders t
             CROSS JOIN LATERAL (SELECT pr.product_id, pr.price, random() AS rnd
                                   FROM product pr
                                  WHERE pr.restaurant_id = t.restaurant_id
                                  ORDER BY rnd
                                  LIMIT 1 + (abs(hashtext(t.order_id::text)) % 3)) p) s;

    INSERT INTO "order" (order_id, client_id, restaurant_id, courier_id, address_id, status,
                         created_at, delivered_at, order_amount, commission, total_amount)
    SELECT t.order_id, t.client_id, t.restaurant_id, t.courier_id, t.address_id, t.status,
           t.created_at, t.delivered_at, a.amt, round(a.amt * 0.1, 2), a.amt + round(a.amt * 0.1, 2)
      FROM tmp_td_orders t
      JOIN (SELECT i.order_id, round(sum(i.price * i.quantity), 2) AS amt
              FROM tmp_td_items i GROUP BY i.order_id) a ON a.order_id = t.order_id;

    INSERT INTO order_structure (order_id, product_id, quantity)
    SELECT i.order_id, i.product_id, i.quantity FROM tmp_td_items i;

    -- доставленные заказы оплачены успешно, остальные — случайный статус; pay_status проставит триггер
    INSERT INTO payment (order_id, payment_type, amount, transaction_id, transaction_at, status)
    SELECT o.order_id,
           (enum_range(NULL::payment_type))[1 + floor(random() * 3)::int],
           o.total_amount,
           'TX-' || replace(exts.uuid_generate_v4()::text, '-', ''),
           t.created_at + random() * interval '30 minutes',
           CASE WHEN t.status = 'доставлен' THEN 'успех'::payment_status
                ELSE (enum_range(NULL::payment_status))[1 + floor(random() * 3)::int] END
      FROM "order" o JOIN tmp_td_orders t ON t.order_id = o.order_id;

    -- ---- review: value*5 строк из допустимых комбинаций (заказ / ресторан / блюдо заказа) ----
    INSERT INTO review (order_id, entity_type, entity_id, review_text, photo_url, rating, created_at)
    SELECT c.order_id, c.entity_type, c.entity_id,
           'Отзыв: ' || md5(random()::text),
           CASE WHEN random() < 0.3 THEN 'https://img.foodexpress.example/r/' || md5(random()::text) || '.jpg' END,
           (1 + floor(random() * 5))::int,
           LEAST(now()::timestamp, c.created_at + interval '1 hour' + random() * interval '3 days')
      FROM (SELECT t.order_id, 'заказ'::review_entity_type AS entity_type, t.order_id AS entity_id, t.created_at
              FROM tmp_td_orders t
            UNION ALL
            SELECT t.order_id, 'ресторан'::review_entity_type, t.restaurant_id, t.created_at
              FROM tmp_td_orders t
            UNION ALL
            SELECT i.order_id, 'блюдо'::review_entity_type, i.product_id, t.created_at
              FROM tmp_td_items i JOIN tmp_td_orders t ON t.order_id = i.order_id) c
     ORDER BY random()
     LIMIT value * 5;

    DROP TABLE pg_temp.tmp_td_orders;
    DROP TABLE pg_temp.tmp_td_items;

    -- ---- courier_pay за 6 месяцев (BR-10.2, BR-10.7) ----
    -- Для месяца k: сумма = коэффициент месяца (courier.coefficient на тот момент) * комиссии доставленных;
    -- затем коэффициент пересчитывается по числу доставок (действует со следующего месяца).
    -- После последней итерации (текущий месяц) courier.coefficient = коэффициент на следующий месяц.
    FOR v_k IN 0..5 LOOP
        v_ms := (date_trunc('month', now()) - make_interval(months => 5 - v_k))::date;
        v_me := (v_ms + interval '1 month')::date;

        INSERT INTO courier_pay (courier_id, year, month, amount, coefficient_used)
        SELECT c.courier_id, extract(year FROM v_ms)::int, extract(month FROM v_ms)::int,
               round(c.coefficient * COALESCE(s.comm, 0), 2), c.coefficient
          FROM courier c
          LEFT JOIN (SELECT o.courier_id, sum(o.commission) AS comm
                       FROM "order" o
                      WHERE o.status = 'доставлен'
                        AND o.delivered_at >= v_ms AND o.delivered_at < v_me
                      GROUP BY o.courier_id) s ON s.courier_id = c.courier_id
         WHERE c.courier_id = ANY (v_couriers);

        UPDATE courier c
           SET coefficient = CASE WHEN s.cnt <= 150 THEN 0.1
                                  WHEN s.cnt <= 250 THEN 0.2
                                  WHEN s.cnt <= 500 THEN 0.3
                                  ELSE 0.5 END
          FROM (SELECT c2.courier_id, count(o.order_id) AS cnt
                  FROM courier c2
                  LEFT JOIN "order" o
                         ON o.courier_id = c2.courier_id
                        AND o.status = 'доставлен'
                        AND o.delivered_at >= v_ms AND o.delivered_at < v_me
                 WHERE c2.courier_id = ANY (v_couriers)
                 GROUP BY c2.courier_id) s
         WHERE c.courier_id = s.courier_id
           AND (c.fired_at IS NULL OR c.fired_at >= v_me);   -- уволенным коэффициент не обновляется (BR-10.6)
    END LOOP;
END $$;
