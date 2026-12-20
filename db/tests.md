# Протокол тестирования под `inspector`

> Колонку «Фактический результат» заполните сами после прогона: я писал скрипты без доступа к PostgreSQL и не запускал их.
> Подключение: `psql -h localhost -U inspector -d <имя_БД>` (пароль `NetoSQL2025`). Перед началом: `SET search_path = tarasyuk_food, exts, public;`

## 0. Подготовка

```bash
createdb foodexpress_test
psql -d foodexpress_test -c 'CREATE SCHEMA IF NOT EXISTS exts; CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA exts;'
pg_restore -d foodexpress_test db/foodexpress_tarasyuk.backup
psql -d foodexpress_test -f db/schema/grants.sql
```

## 1. Тесты

| № | Тикет | Команда | Ожидаемый результат | Фактический результат |
|---|---|---|---|---|
| 1 | 101 | `SELECT count(*) FROM information_schema.tables WHERE table_schema='tarasyuk_food' AND table_type='BASE TABLE';` | 12 | |
| 2 | 101 | `SELECT count(*) FROM information_schema.table_constraints WHERE table_schema='tarasyuk_food' AND constraint_type='FOREIGN KEY';` | 15 (составные FK считаются как по одному) | |
| 3 | 101 | `SELECT count(*) FROM pg_type t JOIN pg_namespace n ON n.oid=t.typnamespace WHERE n.nspname='tarasyuk_food' AND t.typtype='e';` | 8 | |
| 4 | 102 | `CALL insert_test_data(10);` | без ошибок | |
| 5 | 102 | Подсчёт по таблицам (см. запрос ниже) | client/courier/product_category/restaurant = 10; address/product/"order"/review/payment = 50; courier_pay = 60 | |
| 6 | 102 | `CALL insert_test_data(10);` второй раз, без очистки | без ошибок; счётчики удвоились | |
| 7 | 102 | `SELECT count(*) FROM courier WHERE status <> 'уволен';` | ≥ 1 | |
| 8 | 102 | `SELECT count(*) FROM "order" WHERE total_amount < 1000;` | 0 | |
| 9 | 105 | Вставить отзывы 3, 4, 5 на блюдо X (из разных заказов с этим блюдом), затем `SELECT rating FROM product WHERE product_id = X;` | 4.00 | |
| 10 | 105 | Удалить отзыв с оценкой 3 | 4.50 | |
| 11 | 105 | Удалить все отзывы блюда | `rating IS NULL` | |
| 12 | 104 | `CALL add_product('Тест','<id категории>',250,'<id ресторана>',NULL,NULL,'доступно','Описание');` | запись в `product` | |
| 13 | 104 | `CALL add_product('Тест','<id категории>',250,exts.uuid_generate_v4(),NULL,NULL,'доступно','Описание');` | ошибка `foreign_key_violation` (23503) от FK `product_restaurant_id_fkey` | |
| 14 | 104 | `CALL add_product('Тест','<id категории>',-1,'<id ресторана>',NULL,NULL,'доступно','Описание');` | ошибка `check_violation` (23514) от `ck_product_price` | |
| 15 | 106 | `SELECT * FROM get_statistic();` | по строке на ресторан, `total_amount >= avg_amount` | |
| 16 | 107 | `CALL courier_salary();` дважды | в `courier_pay` нет дублей (`count(*)` не меняется при втором вызове) | |
| 17 | 107 | `SELECT status, coefficient FROM courier;` до/после | у «уволен» коэффициент не меняется | |
| 18 | 108 | `SELECT * FROM how_much_money;` | непрерывные месяцы, `prev_commission` у первого NULL, `net_profit = commission - courier_pay` | |
| 19 | 109 | `SELECT count(*) FROM information_schema.tables; SELECT count(*) FROM pg_catalog.pg_tables;` | без `permission denied` | |
| 20 | 103 | `CALL erase_test_data();` затем счётчики по всем таблицам | везде 0 | |
| 21 | 103 | `CALL erase_test_data();` повторно | без ошибок | |
| 22 | 101 | Вставить заказ с `address_id` чужого клиента | ошибка FK `fk_order_client_address` | |
| 23 | 101 | Вставить в `order_structure` блюдо другого ресторана | ошибка «не принадлежит ресторану заказа» | |

Запрос для теста 5:

```sql
SELECT 'client' t, count(*) FROM client UNION ALL SELECT 'courier', count(*) FROM courier
UNION ALL SELECT 'product_category', count(*) FROM product_category UNION ALL SELECT 'restaurant', count(*) FROM restaurant
UNION ALL SELECT 'address', count(*) FROM address UNION ALL SELECT 'product', count(*) FROM product
UNION ALL SELECT 'order', count(*) FROM "order" UNION ALL SELECT 'review', count(*) FROM review
UNION ALL SELECT 'payment', count(*) FROM payment UNION ALL SELECT 'client_address', count(*) FROM client_address
UNION ALL SELECT 'order_structure', count(*) FROM order_structure UNION ALL SELECT 'courier_pay', count(*) FROM courier_pay;
```
