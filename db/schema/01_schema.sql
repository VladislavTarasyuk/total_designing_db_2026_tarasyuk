-- =====================================================================
-- FOOD-101. Физическая схема FoodExpress
-- Схема: tarasyuk_food
-- Порядок и имена столбцов — как в docs/erd.md. Столбцы, которых в ERD нет (логический уровень),
-- добавлены в конец своей сущности, рядом с родственными (см. комментарии).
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

-- ---------------------------------------------------------------------
-- address (BR-3.x)
-- ---------------------------------------------------------------------
CREATE TABLE address (
    address_id       uuid         PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    street           varchar(100) NOT NULL,                      -- BR-3.1
    house_number     varchar(15)  NOT NULL,                      -- BR-3.1
    apartment_office varchar(15)                                 -- BR-3.2 (необязательна)
);
-- Один физический адрес не дублируется; NULL-квартира приравнена к '' (иначе UNIQUE не сработал бы на NULL)
CREATE UNIQUE INDEX ux_address_full ON address (street, house_number, COALESCE(apartment_office, ''));

-- ---------------------------------------------------------------------
-- client (BR-2.x)
-- ---------------------------------------------------------------------
CREATE TABLE client (
    client_id    uuid        PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    login        varchar(50) NOT NULL,
    password     varchar(32) NOT NULL,                           -- md5-хэш = 32 символа (BR-2.3)
    phone_number char(12)    NOT NULL,                           -- '+7' и 10 цифр, фиксированная длина (char в ERD)
    CONSTRAINT uq_client_login UNIQUE (login),                   -- BR-2.2
    CONSTRAINT uq_client_phone UNIQUE (phone_number),            -- BR-2.2
    CONSTRAINT ck_client_phone CHECK (phone_number ~ '^\+7[0-9]{10}$')
);

-- ---------------------------------------------------------------------
-- client_address (связь M:N, BR-2.4, BR-2.5)
-- ---------------------------------------------------------------------
CREATE TABLE client_address (
    client_id  uuid NOT NULL REFERENCES client(client_id),
    address_id uuid NOT NULL REFERENCES address(address_id) ON DELETE RESTRICT,   -- BR-3.5
    CONSTRAINT pk_client_address PRIMARY KEY (client_id, address_id)              -- BR-2.5
);
CREATE INDEX ix_client_address_address ON client_address (address_id);

-- ---------------------------------------------------------------------
-- restaurant (BR-4.x). company_details из ERD разложены на inn / ogrn / settlement_account (1НФ, BR-4.5)
-- ---------------------------------------------------------------------
CREATE TABLE restaurant (
    restaurant_id      uuid              PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    restaurant_name    varchar(150)      NOT NULL,
    address_id         uuid              NOT NULL REFERENCES address(address_id) ON DELETE RESTRICT,
    description        text              NOT NULL,
    work_start         time              NOT NULL,
    work_end           time              NOT NULL,
    inn                varchar(12)       NOT NULL,
    ogrn               varchar(15)       NOT NULL,
    settlement_account varchar(20)       NOT NULL,
    rating             numeric(3,2),                                                  -- агрегат, NULL если отзывов нет (BR-9.7)
    status             restaurant_status NOT NULL,
    CONSTRAINT uq_restaurant_address UNIQUE (address_id),                             -- BR-3.3
    CONSTRAINT ck_restaurant_hours   CHECK (work_end > work_start),                   -- BR-4.4
    CONSTRAINT ck_restaurant_inn     CHECK (inn ~ '^([0-9]{10}|[0-9]{12})$'),         -- ИНН юрлица 10 цифр, ИП 12
    CONSTRAINT ck_restaurant_ogrn    CHECK (ogrn ~ '^([0-9]{13}|[0-9]{15})$'),        -- ОГРН 13 цифр, ОГРНИП 15
    CONSTRAINT ck_restaurant_account CHECK (settlement_account ~ '^[0-9]{20}$'),      -- расчётный счёт 20 цифр
    CONSTRAINT ck_restaurant_rating  CHECK (rating BETWEEN 0 AND 5)                   -- BR-4.2
);

-- ---------------------------------------------------------------------
-- courier (BR-6.x). FIO из ERD разложено на last_name / first_name / middle_name (1НФ, BR-6.1)
-- ---------------------------------------------------------------------
CREATE TABLE courier (
    courier_id       uuid           PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    last_name        varchar(50)    NOT NULL,
    first_name       varchar(50)    NOT NULL,
    middle_name      varchar(50)    NOT NULL,
    phone_number     char(12)       NOT NULL,
    status           courier_status NOT NULL,
    hire_date        date           NOT NULL,
    dismissal_date   date,
    coefficient      numeric(3,2)   NOT NULL DEFAULT 0.1,                                 -- BR-6.5
    CONSTRAINT uq_courier_phone  UNIQUE (phone_number),
    CONSTRAINT ck_courier_phone  CHECK (phone_number ~ '^\+7[0-9]{10}$'),
    CONSTRAINT ck_courier_coef   CHECK (coefficient BETWEEN 0.1 AND 0.5),                 -- BR-6.4
    CONSTRAINT ck_courier_fired  CHECK (status <> 'уволен' OR dismissal_date IS NOT NULL),-- BR-6.3
    CONSTRAINT ck_courier_dates  CHECK (dismissal_date IS NULL OR dismissal_date >= hire_date)
);

-- ---------------------------------------------------------------------
-- product_category (BR-5.7)
-- ---------------------------------------------------------------------
CREATE TABLE product_category (
    product_category_id   uuid         PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    product_category_name varchar(100) NOT NULL,
    CONSTRAINT uq_product_category_name UNIQUE (product_category_name)
);

-- ---------------------------------------------------------------------
-- product (BR-5.x)
-- ---------------------------------------------------------------------
CREATE TABLE product (
    product_id          uuid           PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    product_name        varchar(150)   NOT NULL,
    product_category_id uuid           NOT NULL REFERENCES product_category(product_category_id), -- BR-5.1
    price               numeric(7,2)   NOT NULL,
    restaurant_id       uuid           NOT NULL REFERENCES restaurant(restaurant_id),             -- BR-5.1
    photo_url           text,                                                                    -- BR-5.6
    rating              numeric(3,2),
    status              product_status NOT NULL,
    description         text           NOT NULL,
    CONSTRAINT ck_product_price     CHECK (price >= 0),                                          -- BR-5.3
    CONSTRAINT ck_product_price_max CHECK (price <= 50000),                                      -- BR-11.6: блюдо за миллионы — ошибка ввода
    CONSTRAINT ck_product_rating    CHECK (rating BETWEEN 0 AND 5)                               -- BR-5.4
);
CREATE INDEX ix_product_restaurant ON product (restaurant_id);
CREATE INDEX ix_product_category   ON product (product_category_id);

-- ---------------------------------------------------------------------
-- courier_pay (BR-10.x). Первичный ключ — составной (year, month, courier_id), как в ERD
-- ---------------------------------------------------------------------
CREATE TABLE courier_pay (
    year             smallint      NOT NULL,
    month            smallint      NOT NULL,
    courier_id       uuid          NOT NULL REFERENCES courier(courier_id),
    amount           numeric(8,2)  NOT NULL,                                                -- < 1 000 000: курьер не получает миллионы
    coefficient_used numeric(3,2)  NOT NULL,
    CONSTRAINT pk_courier_pay        PRIMARY KEY (year, month, courier_id),                 -- BR-10.3: одна запись за месяц
    CONSTRAINT ck_courier_pay_year   CHECK (year BETWEEN 2000 AND 2100),
    CONSTRAINT ck_courier_pay_month  CHECK (month BETWEEN 1 AND 12),
    CONSTRAINT ck_courier_pay_amount CHECK (amount >= 0),                                   -- BR-10.4
    CONSTRAINT ck_courier_pay_coef   CHECK (coefficient_used BETWEEN 0.1 AND 0.5)           -- BR-6.4
);
CREATE INDEX ix_courier_pay_courier ON courier_pay (courier_id);

-- ---------------------------------------------------------------------
-- "order" (BR-7.x). Имя в кавычках, чтобы не менять контракт с бэкендом (BR-13.1)
-- ---------------------------------------------------------------------
CREATE TABLE "order" (
    order_id           uuid             PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    courier_id         uuid             NOT NULL REFERENCES courier(courier_id),            -- BR-7.5
    client_id          uuid             NOT NULL REFERENCES client(client_id),
    address_id         uuid             NOT NULL,
    restaurant_id      uuid             NOT NULL REFERENCES restaurant(restaurant_id),
    order_timestamp    timestamp        NOT NULL DEFAULT now(),                             -- BR-7.1
    delivery_timestamp timestamp,                                                           -- BR-7.12
    order_amount       numeric(8,2)     NOT NULL,                                           -- сумма без комиссии (< 1 000 000)
    commission         numeric(8,2)     NOT NULL,
    total_amount       numeric(8,2)     NOT NULL,
    status             order_status     NOT NULL DEFAULT 'создан',
    pay_status         order_pay_status NOT NULL DEFAULT 'ожидает',                         -- поддерживается триггером (BR-8.7)
    description        text             NOT NULL,
    -- BR-7.4: адрес доставки обязан быть адресом ИМЕННО этого клиента
    CONSTRAINT fk_order_client_address FOREIGN KEY (client_id, address_id)
        REFERENCES client_address (client_id, address_id),
    CONSTRAINT ck_order_commission  CHECK (commission = round(order_amount * 0.1, 2)),     -- BR-1.4, BR-7.10
    CONSTRAINT ck_order_total       CHECK (total_amount = order_amount + commission),       -- BR-7.10
    CONSTRAINT ck_order_min_total   CHECK (total_amount >= 1000),                           -- BR-1.8, BR-7.11
    CONSTRAINT ck_order_delivered   CHECK ((status = 'доставлен') = (delivery_timestamp IS NOT NULL)), -- BR-7.12
    CONSTRAINT ck_order_dates       CHECK (delivery_timestamp IS NULL OR delivery_timestamp >= order_timestamp), -- BR-7.13
    CONSTRAINT uq_order_id_total    UNIQUE (order_id, total_amount),                        -- цель FK из payment (BR-8.4)
    CONSTRAINT uq_order_id_client   UNIQUE (order_id, client_id)                            -- цель FK из review (BR-9.2)
);
CREATE INDEX ix_order_restaurant ON "order" (restaurant_id, status);
CREATE INDEX ix_order_client     ON "order" (client_id);
CREATE INDEX ix_order_courier    ON "order" (courier_id, delivery_timestamp);

-- ---------------------------------------------------------------------
-- order_structure (позиции заказа, BR-7.14 .. BR-7.16)
-- ---------------------------------------------------------------------
CREATE TABLE order_structure (
    order_id   uuid         NOT NULL REFERENCES "order"(order_id),
    product_id uuid         NOT NULL REFERENCES product(product_id),
    quantity   numeric(5,2) NOT NULL,
    CONSTRAINT pk_order_structure PRIMARY KEY (order_id, product_id),                       -- BR-7.16
    CONSTRAINT ck_order_structure_qty CHECK (quantity > 0)                                  -- BR-7.15
);
CREATE INDEX ix_order_structure_product ON order_structure (product_id);

-- ---------------------------------------------------------------------
-- payment (попытки оплаты, BR-8.x). В ERD только payment_id и order_id, остальное — логический уровень
-- ---------------------------------------------------------------------
CREATE TABLE payment (
    payment_id            uuid           PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    order_id              uuid           NOT NULL,
    payment_type          payment_type   NOT NULL,                                          -- BR-8.6
    amount                numeric(8,2)   NOT NULL,
    transaction_id        varchar(64)    NOT NULL,
    transaction_timestamp timestamp      NOT NULL,
    status                payment_status NOT NULL,
    CONSTRAINT uq_payment_transaction UNIQUE (transaction_id),                              -- BR-8.3
    -- BR-8.4: сумма попытки = общей сумме заказа (составной FK на (order_id, total_amount))
    CONSTRAINT fk_payment_order_amount FOREIGN KEY (order_id, amount)
        REFERENCES "order" (order_id, total_amount)
);
-- BR-8.1: не более одной успешной попытки на заказ
CREATE UNIQUE INDEX ux_payment_one_success ON payment (order_id) WHERE status = 'успех';
CREATE INDEX ix_payment_order ON payment (order_id);

-- ---------------------------------------------------------------------
-- review (BR-9.x). entity_id полиморфный (блюдо/ресторан/заказ) — целостность в триггере review_check
-- ---------------------------------------------------------------------
CREATE TABLE review (
    review_id        uuid               PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    client_id        uuid               NOT NULL REFERENCES client(client_id),
    review_timestamp timestamp          NOT NULL DEFAULT now(),
    entity_id        uuid               NOT NULL,
    entity_type      review_entity_type NOT NULL,
    order_id         uuid               NOT NULL,
    description      text               NOT NULL,
    photo_url        text,
    rating           smallint           NOT NULL,
    -- BR-9.2: отзыв оставляет тот клиент, чей это заказ
    CONSTRAINT fk_review_order_client FOREIGN KEY (order_id, client_id)
        REFERENCES "order" (order_id, client_id),
    CONSTRAINT ck_review_rating CHECK (rating BETWEEN 1 AND 5),                             -- BR-9.4
    CONSTRAINT uq_review_once   UNIQUE (order_id, entity_type, entity_id)                   -- BR-9.5
);
CREATE INDEX ix_review_entity ON review (entity_type, entity_id);
