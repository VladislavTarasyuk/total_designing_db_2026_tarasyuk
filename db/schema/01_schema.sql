-- =====================================================================
-- FOOD-101. Физическая схема FoodExpress
-- Схема: tarasyuk_food  (замените "tarasyuk" на свою фамилию: sed -i 's/tarasyuk/petrov/g' db/schema/*.sql)
-- Схема exts с расширением uuid-ossp уже существует и НЕ пересоздаётся (BR-13.3).
-- =====================================================================

CREATE SCHEMA IF NOT EXISTS tarasyuk_food;
SET search_path = tarasyuk_food, exts, public;

-- ---------------------------------------------------------------------
-- 8 enum-типов (BR-11.5)
-- ---------------------------------------------------------------------
CREATE TYPE restaurant_status   AS ENUM ('активен', 'неактивен');                                          -- BR-4.3
CREATE TYPE product_status      AS ENUM ('доступно', 'нет_в_наличии', 'архив');                            -- BR-5.5
CREATE TYPE courier_status      AS ENUM ('свободен', 'занят', 'на_доставке', 'уволен');                    -- BR-6.2
CREATE TYPE order_status        AS ENUM ('создан', 'готовится', 'в_доставке', 'доставлен', 'отменён');     -- BR-7.7
CREATE TYPE order_pay_status    AS ENUM ('ожидает', 'оплачен', 'ошибка');                                  -- BR-7.9
CREATE TYPE payment_status      AS ENUM ('успех', 'ошибка', 'в_обработке');                                -- BR-8.2
CREATE TYPE payment_type        AS ENUM ('карта', 'наличные', 'безнал');                                   -- BR-8.2
CREATE TYPE review_entity_type  AS ENUM ('блюдо', 'ресторан', 'заказ');                                    -- BR-9.1

-- Служебная последовательность для генератора тестовых данных (уникальные логины/телефоны/адреса)
CREATE SEQUENCE test_data_seq;

-- ---------------------------------------------------------------------
-- 1. client (BR-2.x)
-- ---------------------------------------------------------------------
CREATE TABLE client (
    client_id  uuid        PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    login      varchar(50) NOT NULL,
    password   varchar(32) NOT NULL,                       -- md5-хэш = 32 символа (BR-2.3)
    phone      varchar(16) NOT NULL,
    CONSTRAINT uq_client_login UNIQUE (login),             -- BR-2.2
    CONSTRAINT uq_client_phone UNIQUE (phone)              -- BR-2.2
);

-- ---------------------------------------------------------------------
-- 2. address (BR-3.x)
-- ---------------------------------------------------------------------
CREATE TABLE address (
    address_id uuid         PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    street     varchar(100) NOT NULL,                      -- BR-3.1
    house      varchar(15)  NOT NULL,                      -- BR-3.1
    apartment  varchar(15)                                 -- BR-3.2 (необязательна)
);
-- Один и тот же физический адрес не дублируется; NULL-квартира приравнивается к ''
CREATE UNIQUE INDEX ux_address_full ON address (street, house, COALESCE(apartment, ''));

-- ---------------------------------------------------------------------
-- 3. client_address (связь M:N, BR-2.4, BR-2.5)
-- ---------------------------------------------------------------------
CREATE TABLE client_address (
    client_id  uuid NOT NULL REFERENCES client(client_id),
    address_id uuid NOT NULL REFERENCES address(address_id) ON DELETE RESTRICT,   -- BR-3.5
    CONSTRAINT pk_client_address PRIMARY KEY (client_id, address_id)              -- BR-2.5
);
CREATE INDEX ix_client_address_address ON client_address (address_id);

-- ---------------------------------------------------------------------
-- 4. restaurant (BR-4.x)
-- ---------------------------------------------------------------------
CREATE TABLE restaurant (
    restaurant_id uuid              PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    name          varchar(150)      NOT NULL,
    description   text              NOT NULL,
    requisites    text              NOT NULL,                                     -- BR-4.5
    rating        numeric(3,2),                                                   -- агрегат, NULL если отзывов нет (BR-9.7)
    status        restaurant_status NOT NULL,
    open_time     time              NOT NULL,
    close_time    time              NOT NULL,
    address_id    uuid              NOT NULL REFERENCES address(address_id) ON DELETE RESTRICT,
    CONSTRAINT uq_restaurant_address UNIQUE (address_id),                         -- BR-3.3
    CONSTRAINT ck_restaurant_rating  CHECK (rating BETWEEN 0 AND 5),              -- BR-4.2
    CONSTRAINT ck_restaurant_hours   CHECK (close_time > open_time)               -- BR-4.4
);

-- ---------------------------------------------------------------------
-- 5. product_category (BR-5.7)
-- ---------------------------------------------------------------------
CREATE TABLE product_category (
    product_category_id uuid         PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    name                varchar(100) NOT NULL,
    CONSTRAINT uq_product_category_name UNIQUE (name)
);

-- ---------------------------------------------------------------------
-- 6. product (BR-5.x)
-- ---------------------------------------------------------------------
CREATE TABLE product (
    product_id          uuid           PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    restaurant_id       uuid           NOT NULL REFERENCES restaurant(restaurant_id),       -- BR-5.1
    product_category_id uuid           NOT NULL REFERENCES product_category(product_category_id), -- BR-5.1
    name                varchar(150)   NOT NULL,
    price               numeric(10,2)  NOT NULL,
    description         text           NOT NULL,
    photo_url           varchar(500),                                                       -- BR-5.6
    rating              numeric(3,2),
    status              product_status NOT NULL,
    CONSTRAINT ck_product_price  CHECK (price >= 0),                                        -- BR-5.3
    CONSTRAINT ck_product_rating CHECK (rating BETWEEN 0 AND 5)                             -- BR-5.4
);
CREATE INDEX ix_product_restaurant ON product (restaurant_id);
CREATE INDEX ix_product_category   ON product (product_category_id);

-- ---------------------------------------------------------------------
-- 7. courier (BR-6.x)
-- ---------------------------------------------------------------------
CREATE TABLE courier (
    courier_id  uuid           PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    full_name   varchar(150)   NOT NULL,
    phone       varchar(16)    NOT NULL,
    status      courier_status NOT NULL,
    hired_at    date           NOT NULL,
    fired_at    date,
    coefficient numeric(3,2)   NOT NULL DEFAULT 0.1,                                        -- BR-6.5
    CONSTRAINT uq_courier_phone  UNIQUE (phone),
    CONSTRAINT ck_courier_coef   CHECK (coefficient BETWEEN 0.1 AND 0.5),                   -- BR-6.4
    CONSTRAINT ck_courier_fired  CHECK (status <> 'уволен' OR fired_at IS NOT NULL),        -- BR-6.3
    CONSTRAINT ck_courier_dates  CHECK (fired_at IS NULL OR fired_at >= hired_at)
);

-- ---------------------------------------------------------------------
-- 8. courier_pay (BR-10.x)
-- ---------------------------------------------------------------------
CREATE TABLE courier_pay (
    courier_pay_id   uuid          PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    courier_id       uuid          NOT NULL REFERENCES courier(courier_id),
    year             smallint      NOT NULL,
    month            smallint      NOT NULL,
    amount           numeric(12,2) NOT NULL,
    coefficient_used numeric(3,2)  NOT NULL,
    CONSTRAINT uq_courier_pay_period UNIQUE (courier_id, year, month),                      -- BR-10.3
    CONSTRAINT ck_courier_pay_month  CHECK (month BETWEEN 1 AND 12),
    CONSTRAINT ck_courier_pay_amount CHECK (amount >= 0),                                   -- BR-10.4
    CONSTRAINT ck_courier_pay_coef   CHECK (coefficient_used BETWEEN 0.1 AND 0.5)           -- BR-6.4
);

-- ---------------------------------------------------------------------
-- 9. "order" (BR-7.x). Имя в кавычках, чтобы контракт с бэкендом не менялся (BR-13.1)
-- ---------------------------------------------------------------------
CREATE TABLE "order" (
    order_id      uuid           PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    client_id     uuid           NOT NULL REFERENCES client(client_id),
    restaurant_id uuid           NOT NULL REFERENCES restaurant(restaurant_id),
    courier_id    uuid           NOT NULL REFERENCES courier(courier_id),                   -- BR-7.5
    address_id    uuid           NOT NULL,
    status        order_status   NOT NULL DEFAULT 'создан',
    pay_status    order_pay_status NOT NULL DEFAULT 'ожидает',                              -- поддерживается триггером (BR-8.7)
    created_at    timestamp      NOT NULL DEFAULT now(),
    delivered_at  timestamp,
    order_amount  numeric(12,2)  NOT NULL,                                                  -- сумма без комиссии
    commission    numeric(12,2)  NOT NULL,
    total_amount  numeric(12,2)  NOT NULL,
    -- BR-7.4: адрес доставки обязан быть адресом ИМЕННО этого клиента
    CONSTRAINT fk_order_client_address FOREIGN KEY (client_id, address_id)
        REFERENCES client_address (client_id, address_id),
    CONSTRAINT ck_order_commission  CHECK (commission = round(order_amount * 0.1, 2)),     -- BR-1.4, BR-7.10
    CONSTRAINT ck_order_total       CHECK (total_amount = order_amount + commission),       -- BR-7.10
    CONSTRAINT ck_order_min_total   CHECK (total_amount >= 1000),                           -- BR-1.8, BR-7.11
    CONSTRAINT ck_order_delivered   CHECK ((status = 'доставлен') = (delivered_at IS NOT NULL)), -- BR-7.12
    CONSTRAINT ck_order_dates       CHECK (delivered_at IS NULL OR delivered_at >= created_at), -- BR-7.13
    CONSTRAINT uq_order_id_total    UNIQUE (order_id, total_amount)                         -- цель FK из payment (BR-8.4)
);
CREATE INDEX ix_order_restaurant ON "order" (restaurant_id, status);
CREATE INDEX ix_order_client     ON "order" (client_id);
CREATE INDEX ix_order_courier    ON "order" (courier_id, delivered_at);

-- ---------------------------------------------------------------------
-- 10. order_structure (позиции заказа, BR-7.14 .. BR-7.16)
-- ---------------------------------------------------------------------
CREATE TABLE order_structure (
    order_id   uuid         NOT NULL REFERENCES "order"(order_id),
    product_id uuid         NOT NULL REFERENCES product(product_id),
    quantity   numeric(8,2) NOT NULL,
    CONSTRAINT pk_order_structure PRIMARY KEY (order_id, product_id),                       -- BR-7.16
    CONSTRAINT ck_order_structure_qty CHECK (quantity > 0)                                  -- BR-7.15
);
CREATE INDEX ix_order_structure_product ON order_structure (product_id);

-- ---------------------------------------------------------------------
-- 11. payment (попытки оплаты, BR-8.x)
-- ---------------------------------------------------------------------
CREATE TABLE payment (
    payment_id     uuid           PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    order_id       uuid           NOT NULL,
    payment_type   payment_type   NOT NULL,                                                 -- BR-8.6
    amount         numeric(12,2)  NOT NULL,
    transaction_id varchar(64)    NOT NULL,
    transaction_at timestamp      NOT NULL,
    status         payment_status NOT NULL,
    CONSTRAINT uq_payment_transaction UNIQUE (transaction_id),                              -- BR-8.3
    -- BR-8.4: сумма попытки = общей сумме заказа (составной FK на (order_id, total_amount))
    CONSTRAINT fk_payment_order_amount FOREIGN KEY (order_id, amount)
        REFERENCES "order" (order_id, total_amount)
);
-- BR-8.1: не более одной успешной попытки на заказ
CREATE UNIQUE INDEX ux_payment_one_success ON payment (order_id) WHERE status = 'успех';
CREATE INDEX ix_payment_order ON payment (order_id);

-- ---------------------------------------------------------------------
-- 12. review (BR-9.x). entity_id полиморфный (блюдо/ресторан/заказ) — целостность в триггере review_check
-- ---------------------------------------------------------------------
CREATE TABLE review (
    review_id   uuid               PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    order_id    uuid               NOT NULL REFERENCES "order"(order_id),                   -- BR-9.2
    entity_type review_entity_type NOT NULL,
    entity_id   uuid               NOT NULL,
    review_text text               NOT NULL,
    photo_url   varchar(500),
    rating      smallint           NOT NULL,
    created_at  timestamp          NOT NULL DEFAULT now(),
    CONSTRAINT ck_review_rating CHECK (rating BETWEEN 1 AND 5),                             -- BR-9.4
    CONSTRAINT uq_review_once   UNIQUE (order_id, entity_type, entity_id)                   -- BR-9.5
);
CREATE INDEX ix_review_entity ON review (entity_type, entity_id);
