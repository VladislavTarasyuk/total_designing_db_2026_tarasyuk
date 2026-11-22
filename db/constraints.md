# Ограничения схемы `tarasyuk_food`

Формат: ограничение → таблица → зачем → бизнес-правило. Тикет: FOOD-101.

## Общие решения

- Все PK — `uuid DEFAULT exts.uuid_generate_v4()` (BR-11.1).
- Все enum — `CREATE TYPE ... AS ENUM` (BR-11.5): `restaurant_status`, `product_status`, `courier_status`, `order_status`, `order_pay_status`, `payment_status`, `payment_type`, `review_entity_type`.
- Таблица `"order"` оставлена с именем в кавычках, чтобы не менять контракт с бэкендом (BR-13.1).
- `NOT NULL` стоит на всех столбцах, кроме разрешённых BR-11.3: `address.apartment`, `product.photo_url`, `review.photo_url`, `courier.fired_at`, `order.delivered_at`, `restaurant.rating`, `product.rating`.
- Все даты — `timestamp`/`date` без зоны, т.е. в часовом поясе сервера (BR-11.2).
- Длины `varchar`: пароль 32 (md5), телефон 16 (`+7` и 10 цифр с запасом), логин 50, названия 100–150, URL 500, `transaction_id` 64 — запас под внешние ID провайдера (BR-11.6).

## UNIQUE / PK

| Ограничение | Таблица | Обоснование | BR |
|---|---|---|---|
| `uq_client_login` | client | Логин уникален | BR-2.2 |
| `uq_client_phone` | client | Телефон уникален | BR-2.2 |
| `pk_client_address (client_id, address_id)` | client_address | Один адрес нельзя привязать к клиенту дважды; разные клиенты могут делить адрес | BR-2.4, BR-2.5 |
| `ux_address_full (street, house, COALESCE(apartment,''))` | address | Нет дублей физического адреса; NULL-квартира приравнена к пустой, иначе UNIQUE не сработал бы на NULL | BR-3.1, BR-3.2 |
| `uq_restaurant_address (address_id)` | restaurant | Два ресторана не делят адрес | BR-3.3 |
| `uq_product_category_name` | product_category | Справочник без дублей названий | BR-5.7 |
| `uq_courier_phone` | courier | Телефон сотрудника не повторяется | BR-6.1 |
| `uq_courier_pay_period (courier_id, year, month)` | courier_pay | Одна запись курьера за месяц; на нём же строится идемпотентность `courier_salary` | BR-10.3 |
| `pk_order_structure (order_id, product_id)` | order_structure | Блюдо в заказе встречается один раз, дальше растёт количество | BR-7.16 |
| `uq_order_id_total (order_id, total_amount)` | "order" | Служебный: цель составного FK из `payment` | BR-8.4 |
| `uq_payment_transaction (transaction_id)` | payment | Внешний ID транзакции уникален | BR-8.3 |
| `ux_payment_one_success` (частичный, `WHERE status='успех'`) | payment | Не более одной успешной попытки на заказ | BR-8.1 |
| `uq_review_once (order_id, entity_type, entity_id)` | review | Не более одного отзыва на объект в рамках заказа | BR-9.5 |

## CHECK

| Ограничение | Таблица | Условие | BR |
|---|---|---|---|
| `ck_restaurant_rating` | restaurant | `rating BETWEEN 0 AND 5` (NULL допустим) | BR-4.2 |
| `ck_restaurant_hours` | restaurant | `close_time > open_time` | BR-4.4 |
| `ck_product_price` | product | `price >= 0` | BR-5.3 |
| `ck_product_rating` | product | `rating BETWEEN 0 AND 5` | BR-5.4 |
| `ck_courier_coef` | courier | `coefficient BETWEEN 0.1 AND 0.5`; `DEFAULT 0.1` | BR-6.4, BR-6.5 |
| `ck_courier_fired` | courier | `status <> 'уволен' OR fired_at IS NOT NULL` — уволенному нужна дата, работающему не обязательна | BR-6.3 |
| `ck_courier_dates` | courier | `fired_at IS NULL OR fired_at >= hired_at` | BR-6.1 |
| `ck_courier_pay_month` | courier_pay | `month BETWEEN 1 AND 12` | BR-10.1 |
| `ck_courier_pay_amount` | courier_pay | `amount >= 0` | BR-10.4 |
| `ck_courier_pay_coef` | courier_pay | `coefficient_used BETWEEN 0.1 AND 0.5` | BR-6.4 |
| `ck_order_commission` | "order" | `commission = round(order_amount*0.1, 2)` | BR-1.4, BR-7.10 |
| `ck_order_total` | "order" | `total_amount = order_amount + commission` | BR-7.10 |
| `ck_order_min_total` | "order" | `total_amount >= 1000` (вместе с комиссией; т.к. сумма блюд ≥ 1000 влечёт total ≥ 1100, а правило сформулировано про общую сумму) | BR-1.8, BR-7.11 |
| `ck_order_delivered` | "order" | `(status='доставлен') = (delivered_at IS NOT NULL)` — время доставки есть ровно у доставленных | BR-7.12 |
| `ck_order_dates` | "order" | `delivered_at >= created_at` | BR-7.13 |
| `ck_order_structure_qty` | order_structure | `quantity > 0`, тип `numeric(8,2)` допускает 0.5 | BR-7.15 |
| `ck_review_rating` | review | `rating BETWEEN 1 AND 5` | BR-9.4 |

## FOREIGN KEY

| FK | Откуда → Куда | Примечание | BR |
|---|---|---|---|
| `client_address.client_id` | → client | | BR-2.4 |
| `client_address.address_id` | → address, `ON DELETE RESTRICT` | Адрес не удаляется вместе с клиентом | BR-3.5 |
| `restaurant.address_id` | → address, `ON DELETE RESTRICT` | Адрес сохраняется при удалении ресторана | BR-3.3, BR-3.5 |
| `product.restaurant_id` | → restaurant | Блюдо принадлежит ровно одному ресторану | BR-5.1 |
| `product.product_category_id` | → product_category | Ровно одна категория | BR-5.1 |
| `courier_pay.courier_id` | → courier | | BR-10.1 |
| `"order".client_id` | → client | | BR-7.2 |
| `"order".restaurant_id` | → restaurant | | BR-7.2 |
| `"order".courier_id` | → courier | `NOT NULL`: доставку выполняет курьер | BR-7.5 |
| `fk_order_client_address (client_id, address_id)` | → client_address | **Составной**: адрес доставки — только из адресов этого клиента | BR-7.4 |
| `order_structure.order_id` | → "order" | | BR-7.14 |
| `order_structure.product_id` | → product | | BR-7.14 |
| `fk_payment_order_amount (order_id, amount)` | → "order"(order_id, total_amount) | **Составной**: сумма попытки равна общей сумме заказа | BR-8.1, BR-8.4 |
| `review.order_id` | → "order" | Отзыв всегда связан с заказом | BR-9.2 |

`review.entity_id` — полиморфная ссылка (блюдо/ресторан/заказ), обычный FK невозможен; целостность обеспечивает триггер `review_check`.

## Триггеры (правила, которые не выражаются декларативно)

| Триггер | Таблица | Что обеспечивает | BR |
|---|---|---|---|
| `trg_order_structure_check` | order_structure | Блюдо принадлежит ресторану заказа. Сделано триггером, а не копированием `restaurant_id` в `order_structure`, чтобы не нарушать 3НФ | BR-7.3 |
| `trg_review_check` | review | `entity_id` соответствует `entity_type` и реально относится к заказу (`заказ` → сам заказ, `ресторан` → ресторан заказа, `блюдо` → позиция заказа) | BR-9.1, BR-9.2 |
| `trg_rating_change` → `rating_change()` | review | Пересчёт `product.rating` / `restaurant.rating` на INSERT/UPDATE/DELETE; нет отзывов → NULL; AFTER-триггер меняет другие таблицы, поэтому рекурсии нет | BR-9.6, BR-9.7 |
| `trg_payment_sync_order_status` | payment | `order.pay_status`: есть успех → «оплачен»; есть «в обработке» без успеха → «ожидает»; все ошибки → «ошибка»; попыток нет → «ожидает» | BR-7.8, BR-8.7 |

## Нормализация (3НФ)

Таблицы приведены в 3НФ: многие-ко-многим вынесены в `client_address` и `order_structure`, платёжные попытки — в `payment`, категории — в справочник, адреса — в `address`; ФИО и город не дублируются; тип оплаты хранится у попытки, а не у заказа (BR-8.6).

Осознанные отступления, которых требует само ТЗ:

1. `order.commission` и `order.total_amount` вычисляемы из `order_amount`. BR-7.10 прямо требует хранить все три, значения защищены CHECK-ами (`ck_order_commission`, `ck_order_total`) и фиксируют историю при смене цен.
2. `order.pay_status`, `product.rating`, `restaurant.rating` — агрегаты, которые ТЗ требует хранить (BR-7.8, BR-9.6); консистентность гарантируют триггеры.

## Известное ограничение

Совпадение `order.order_amount` с суммой `price*quantity` по позициям схемой не проверяется: цена блюда может меняться позже, а заказ должен хранить сумму на момент оформления. Генератор `insert_test_data` считает `order_amount` по позициям.
