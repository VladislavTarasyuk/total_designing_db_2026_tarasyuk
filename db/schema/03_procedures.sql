-- =====================================================================
-- FOOD-102 insert_test_data, FOOD-103 erase_test_data,
-- FOOD-104 add_product, FOOD-107 courier_salary
-- =====================================================================
SET search_path = tarasyuk_food, exts, public;

-- ---------------------------------------------------------------------
-- FOOD-103. Очистка всех данных (типы, функции, триггеры, представления не трогаем)
-- Один TRUNCATE по всем таблицам сразу -> порядок FK не важен, повторный вызов безопасен.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE erase_test_data()
LANGUAGE plpgsql SET search_path = tarasyuk_food, exts, public AS $$
BEGIN
    TRUNCATE TABLE review, payment, order_structure, "order", product,
                   client_address, courier_pay, courier, restaurant,
                   client, product_category, address;
END $$;

-- ---------------------------------------------------------------------
-- FOOD-104. Добавление блюда. Параметры = атрибуты product в порядке ERD, кроме product_id.
-- Проверок «вручную» нет: целостность гарантируют ограничения таблицы product.
--   несуществующий ресторан / категория -> ERROR 23503 foreign_key_violation
--       (PostgreSQL называет ограничение и ключ: ... is not present in table "restaurant")
--   отрицательная цена, цена > 50000, рейтинг вне 0..5 -> ERROR 23514 check_violation (ck_product_price ...)
--   NULL в обязательном поле -> ERROR 23502 not_null_violation
-- Бэкенд видит SQLSTATE и имя ограничения и сам показывает пользователю нужное сообщение.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE add_product(
    product_name        varchar,
    product_category_id uuid,
    price               numeric,
    restaurant_id       uuid,
    photo_url           text,
    rating              numeric,
    status              product_status,
    description         text
)
LANGUAGE sql SET search_path = tarasyuk_food, exts, public AS $$
    INSERT INTO product (product_name, product_category_id, price, restaurant_id,
                         photo_url, rating, status, description)
    VALUES (product_name, product_category_id, price, restaurant_id,
            photo_url, rating, status, description);
$$;

-- ---------------------------------------------------------------------
-- FOOD-107. Зарплата курьеров за ТЕКУЩИЙ месяц (BR-10.x)
-- Месяц доставки определяется по order.delivery_timestamp.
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
                    AND o.delivery_timestamp >= v_ms AND o.delivery_timestamp < v_me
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
                    AND o.delivery_timestamp >= v_ms AND o.delivery_timestamp < v_me
             GROUP BY c2.courier_id) s
     WHERE c.courier_id = s.courier_id
       AND c.status <> 'уволен';
END $$;

-- ---------------------------------------------------------------------
-- FOOD-102. Генератор тестовых данных
-- Можно вызывать многократно без очистки. Распределение — BR-11.7.
-- Окно дат — 6 календарных месяцев (текущий + 5 предыдущих).
--
-- Генерация строк (по AC): длина от 1 до N символов, не больше varchar(N):
--     substr(repeat(md5(random()::text), k), 1, min + floor(random() * (max - min + 1)))
--   Для полей с UNIQUE нижняя граница длины поднята до 16 символов (16^16 вариантов),
--   иначе строки длины 1..3 неизбежно давали бы коллизии.
--   Телефон char(12) = '+7' и 10 цифр. Уникальность внутри одного вызова гарантирована арифметикой:
--   (база + g * 7919) mod 10^10 — разные g дают разные номера (7919 взаимно просто с 10^10),
--   база случайна для каждого вызова; коллизия между вызовами ≈ n·m / 10^10.
--
-- Без временных таблиц и последовательностей: идентификаторы заказов хранятся в массиве v_orders,
-- позиции и платежи читают заказы из таблицы "order". Сумма заказа появляется после позиций, поэтому
-- заказ вставляется с минимально допустимой суммой 1000/100/1100, а затем UPDATE выставляет фактические суммы.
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
    v_orders    uuid[];
    v_pb_client  bigint := floor(random() * 1e10)::bigint;   -- база телефонов клиентов
    v_pb_courier bigint := floor(random() * 1e10)::bigint;   -- база телефонов курьеров
    v_ws        date := (date_trunc('month', now()) - interval '5 months')::date;  -- начало окна дат
    v_ms        date;
    v_me        date;
    v_k         int;
BEGIN
    IF value IS NULL OR value < 1 THEN
        RAISE EXCEPTION 'Параметр value должен быть >= 1';
    END IF;

    -- ---- client: value строк (BR-2.3: пароль = md5(random()::text)) ----
    WITH ins AS (
        INSERT INTO client (login, password, phone_number)
        SELECT substr(repeat(md5(random()::text), 2), 1, 16 + floor(random() * 35)::int),        -- 16..50
               md5(random()::text),                                                              -- 32
               '+7' || lpad(((v_pb_client + g::bigint * 7919) % 10000000000)::text, 10, '0')     -- 12
          FROM generate_series(1, value) g
        RETURNING client_id)
    SELECT array_agg(client_id) INTO v_clients FROM ins;

    -- ---- courier: value строк; первый — гарантированно работающий с первого дня окна (BR-6.6) ----
    WITH base AS (
        SELECT g,
               CASE WHEN g = 1 THEN 'свободен'::courier_status
                    ELSE (enum_range(NULL::courier_status))[1 + floor(random() * 4)::int] END AS st,
               CASE WHEN g = 1 THEN 0 ELSE floor(random() * 20)::int END AS hire_off
          FROM generate_series(1, value) g),
    ins AS (
        INSERT INTO courier (last_name, first_name, middle_name, phone_number, status,
                             hire_date, dismissal_date, coefficient)
        SELECT substr(repeat(md5(random()::text), 2), 1, 1 + floor(random() * 50)::int),         -- 1..50
               substr(repeat(md5(random()::text), 2), 1, 1 + floor(random() * 50)::int),
               substr(repeat(md5(random()::text), 2), 1, 1 + floor(random() * 50)::int),
               '+7' || lpad(((v_pb_courier + b.g::bigint * 7919) % 10000000000)::text, 10, '0'),
               b.st,
               v_ws + b.hire_off,
               CASE WHEN b.st = 'уволен'
                    THEN v_ws + b.hire_off + 30
                         + floor(random() * greatest(1, current_date - (v_ws + b.hire_off) - 30))::int
               END,
               0.1                                                                               -- BR-6.5
          FROM base b
        RETURNING courier_id)
    SELECT array_agg(courier_id) INTO v_couriers FROM ins;

    -- ---- product_category: value строк ----
    WITH ins AS (
        INSERT INTO product_category (product_category_name)
        SELECT substr(repeat(md5(random()::text), 4), 1, 16 + floor(random() * 85)::int)         -- 16..100
          FROM generate_series(1, value)
        RETURNING product_category_id)
    SELECT array_agg(product_category_id) INTO v_cats FROM ins;

    -- ---- address: value под рестораны + value*4 под клиентов (BR-11.7) ----
    WITH ins AS (
        INSERT INTO address (street, house_number)
        SELECT substr(repeat(md5(random()::text), 4), 1, 8 + floor(random() * 93)::int),         -- 8..100
               (1 + floor(random() * 400))::int::text
          FROM generate_series(1, value)
        RETURNING address_id)
    SELECT array_agg(address_id) INTO v_rest_addr FROM ins;

    WITH ins AS (
        INSERT INTO address (street, house_number, apartment_office)
        SELECT substr(repeat(md5(random()::text), 4), 1, 8 + floor(random() * 93)::int),
               (1 + floor(random() * 400))::int::text,
               CASE WHEN random() < 0.7 THEN (1 + floor(random() * 200))::int::text END          -- BR-3.2: бывает NULL
          FROM generate_series(1, value * 4)
        RETURNING address_id)
    SELECT array_agg(address_id) INTO v_cli_addr FROM ins;

    -- ---- restaurant: value строк, по одному адресу на ресторан (BR-3.3) ----
    WITH ins AS (
        INSERT INTO restaurant (restaurant_name, address_id, description, work_start, work_end,
                                inn, ogrn, settlement_account, status)
        SELECT substr(repeat(md5(random()::text), 5), 1, 1 + floor(random() * 150)::int),        -- 1..150
               v_rest_addr[g],
               substr(repeat(md5(random()::text), 8), 1, 20 + floor(random() * 200)::int),
               time '07:00' + floor(random() * 4) * interval '1 hour',
               time '20:00' + floor(random() * 4) * interval '1 hour',
               lpad(floor(random() * 1e12)::bigint::text, 12, '0'),                              -- 12 цифр
               lpad(floor(random() * 1e13)::bigint::text, 13, '0'),                              -- 13 цифр
               lpad(floor(random() * 1e10)::bigint::text, 10, '0') ||
               lpad(floor(random() * 1e10)::bigint::text, 10, '0'),                              -- 20 цифр
               (enum_range(NULL::restaurant_status))[1 + floor(random() * 2)::int]
          FROM generate_series(1, value) g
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
    INSERT INTO product (product_name, product_category_id, price, restaurant_id, photo_url,
                         status, description)
    SELECT substr(repeat(md5(random()::text), 5), 1, 1 + floor(random() * 150)::int),           -- 1..150
           v_cats[1 + floor(random() * array_length(v_cats, 1))::int],
           round((50 + random() * 2950)::numeric, 2),                                            -- 50..3000
           v_rests[((g - 1) % value) + 1],
           CASE WHEN random() < 0.5
                THEN 'https://' || substr(repeat(md5(random()::text), 10), 1, 1 + floor(random() * 300)::int)
           END,
           (enum_range(NULL::product_status))[1 + floor(random() * 3)::int],
           substr(repeat(md5(random()::text), 8), 1, 20 + floor(random() * 200)::int)
      FROM generate_series(1, value * 5) g;

    -- ---- "order": value*5 заказов; суммы-заглушки 1000/100/1100 допустимы по CHECK ----
    v_orders := ARRAY(SELECT exts.uuid_generate_v4() FROM generate_series(1, value * 5));

    INSERT INTO "order" (order_id, courier_id, client_id, address_id, restaurant_id,
                         order_timestamp, delivery_timestamp, order_amount, commission, total_amount,
                         status, description)
    SELECT b.order_id,
           -- курьер, работавший на момент заказа
           (SELECT c.courier_id FROM courier c
             WHERE c.courier_id = ANY (v_couriers)
               AND c.hire_date <= b.order_timestamp::date
               AND (c.dismissal_date IS NULL OR c.dismissal_date > (b.order_timestamp + interval '3 hours')::date)
             ORDER BY random() LIMIT 1),
           b.client_id,
           -- адрес доставки — один из адресов этого клиента (BR-7.4)
           (SELECT ca.address_id FROM client_address ca
             WHERE ca.client_id = b.client_id ORDER BY random() LIMIT 1),
           b.restaurant_id,
           b.order_timestamp,
           CASE WHEN b.status = 'доставлен'
                THEN b.order_timestamp + interval '20 minutes' + random() * interval '60 minutes' END,
           1000, 100, 1100,
           b.status,
           substr(repeat(md5(random()::text), 8), 1, 20 + floor(random() * 200)::int)
      FROM (SELECT v_orders[g]                                           AS order_id,
                   v_clients[1 + floor(random() * value)::int]           AS client_id,
                   v_rests[1 + floor(random() * value)::int]             AS restaurant_id,
                   CASE WHEN random() < 0.6 THEN 'доставлен'::order_status
                        ELSE (enum_range(NULL::order_status))[1 + floor(random() * 5)::int] END AS status,
                   v_ws::timestamp
                     + random() * (now()::timestamp - interval '3 hours' - v_ws::timestamp) AS order_timestamp
              FROM generate_series(1, value * 5) g) b;

    -- ---- order_structure: 1–3 разных блюда ресторана заказа; первое количество подобрано под сумму >= 1000 (BR-1.8) ----
    INSERT INTO order_structure (order_id, product_id, quantity)
    SELECT s.order_id, s.product_id,
           CASE WHEN s.rn = 1 THEN ceil(1000 / s.price) + floor(random() * 2)
                ELSE 1 + floor(random() * 3) END
      FROM (SELECT o.order_id, p.product_id, p.price,
                   row_number() OVER (PARTITION BY o.order_id ORDER BY p.rnd) AS rn
              FROM "order" o
             CROSS JOIN LATERAL (SELECT pr.product_id, pr.price, random() AS rnd
                                   FROM product pr
                                  WHERE pr.restaurant_id = o.restaurant_id
                                  ORDER BY rnd
                                  LIMIT 1 + (abs(hashtext(o.order_id::text)) % 3)) p
             WHERE o.order_id = ANY (v_orders)) s;

    -- ---- фактические суммы заказов по позициям (BR-7.10) ----
    UPDATE "order" o
       SET order_amount = a.amt,
           commission   = round(a.amt * 0.1, 2),
           total_amount = a.amt + round(a.amt * 0.1, 2)
      FROM (SELECT os.order_id, round(sum(p.price * os.quantity), 2) AS amt
              FROM order_structure os
              JOIN product p ON p.product_id = os.product_id
             WHERE os.order_id = ANY (v_orders)
             GROUP BY os.order_id) a
     WHERE o.order_id = a.order_id;

    -- ---- payment: value*5 строк, по одной попытке на заказ; доставленные оплачены, pay_status проставит триггер ----
    INSERT INTO payment (order_id, payment_type, amount, transaction_id, transaction_timestamp, status)
    SELECT o.order_id,
           (enum_range(NULL::payment_type))[1 + floor(random() * 3)::int],
           o.total_amount,
           substr(repeat(md5(random()::text), 2), 1, 16 + floor(random() * 49)::int),            -- 16..64
           o.order_timestamp + random() * interval '30 minutes',
           CASE WHEN o.status = 'доставлен' THEN 'успех'::payment_status
                ELSE (enum_range(NULL::payment_status))[1 + floor(random() * 3)::int] END
      FROM "order" o
     WHERE o.order_id = ANY (v_orders);

    -- ---- review: value*5 строк из допустимых комбинаций (заказ / ресторан / блюдо заказа, BR-9.2, BR-9.5) ----
    INSERT INTO review (client_id, review_timestamp, entity_id, entity_type, order_id,
                        description, photo_url, rating)
    SELECT c.client_id,
           LEAST(now()::timestamp, c.order_timestamp + interval '1 hour' + random() * interval '3 days'),
           c.entity_id, c.entity_type, c.order_id,
           substr(repeat(md5(random()::text), 8), 1, 20 + floor(random() * 200)::int),
           CASE WHEN random() < 0.3
                THEN 'https://' || substr(repeat(md5(random()::text), 10), 1, 1 + floor(random() * 300)::int)
           END,
           (1 + floor(random() * 5))::int
      FROM (SELECT o.order_id, o.client_id, 'заказ'::review_entity_type AS entity_type,
                   o.order_id AS entity_id, o.order_timestamp
              FROM "order" o WHERE o.order_id = ANY (v_orders)
            UNION ALL
            SELECT o.order_id, o.client_id, 'ресторан'::review_entity_type, o.restaurant_id, o.order_timestamp
              FROM "order" o WHERE o.order_id = ANY (v_orders)
            UNION ALL
            SELECT os.order_id, o.client_id, 'блюдо'::review_entity_type, os.product_id, o.order_timestamp
              FROM order_structure os JOIN "order" o ON o.order_id = os.order_id
             WHERE os.order_id = ANY (v_orders)) c
     ORDER BY random()
     LIMIT value * 5;

    -- ---- courier_pay за 6 месяцев (BR-10.2, BR-10.7) ----
    -- Для месяца k: сумма = коэффициент месяца (courier.coefficient на тот момент) * комиссии доставленных;
    -- затем коэффициент пересчитывается по числу доставок (действует со следующего месяца).
    -- После последней итерации (текущий месяц) courier.coefficient = коэффициент на следующий месяц.
    FOR v_k IN 0..5 LOOP
        v_ms := (date_trunc('month', now()) - make_interval(months => 5 - v_k))::date;
        v_me := (v_ms + interval '1 month')::date;

        INSERT INTO courier_pay (year, month, courier_id, amount, coefficient_used)
        SELECT extract(year FROM v_ms)::int, extract(month FROM v_ms)::int, c.courier_id,
               round(c.coefficient * COALESCE(s.comm, 0), 2), c.coefficient
          FROM courier c
          LEFT JOIN (SELECT o.courier_id, sum(o.commission) AS comm
                       FROM "order" o
                      WHERE o.status = 'доставлен'
                        AND o.delivery_timestamp >= v_ms AND o.delivery_timestamp < v_me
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
                        AND o.delivery_timestamp >= v_ms AND o.delivery_timestamp < v_me
                 WHERE c2.courier_id = ANY (v_couriers)
                 GROUP BY c2.courier_id) s
         WHERE c.courier_id = s.courier_id
           AND (c.dismissal_date IS NULL OR c.dismissal_date >= v_me);   -- уволенным коэффициент не обновляется (BR-10.6)
    END LOOP;
END $$;
