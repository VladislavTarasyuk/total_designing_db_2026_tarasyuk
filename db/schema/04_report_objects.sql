-- =====================================================================
-- FOOD-106 get_statistic(), FOOD-108 how_much_money
-- =====================================================================
SET search_path = tarasyuk_food, exts, public;

-- ---------------------------------------------------------------------
-- FOOD-106. Статистика по ресторанам (контракт с бэкендом: имена колонок менять нельзя, BR-13.2)
-- Оптимизация (BR-11.8):
--   * таблица "order" читается ОДИН раз: CTE d (MATERIALIZED) отбирает доставленные заказы,
--     дальше все агрегаты строятся из d, а не из новых сканов "order";
--   * total_amount / avg_amount — обычные SUM / AVG, без оконных функций и подзапросов;
--   * лучший клиент / лучшее блюдо — DISTINCT ON по убыванию счётчика. При равенстве берётся
--     любая из равных строк (по ТЗ «если несколько — случайный»), отдельной сортировки по random() нет.
--   * ресторан в order_structure определяется заказом d (триггер гарантирует, что блюдо — из ресторана заказа),
--     поэтому join с product не нужен.
-- best_user = client.login (BR-2.6).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION get_statistic()
RETURNS TABLE (restaurant_name   varchar,
               best_product_name varchar,
               total_amount      numeric,
               avg_amount        numeric,
               best_user         varchar)
LANGUAGE sql STABLE SET search_path = tarasyuk_food, exts, public AS $$
    WITH d AS MATERIALIZED (
        SELECT o.order_id, o.restaurant_id, o.client_id, o.total_amount
          FROM "order" o
         WHERE o.status = 'доставлен'
    ),
    rt AS (
        SELECT d.restaurant_id, sum(d.total_amount) AS total_sum, avg(d.total_amount) AS avg_sum
          FROM d
         GROUP BY d.restaurant_id
    ),
    bu AS (
        SELECT DISTINCT ON (x.restaurant_id) x.restaurant_id, x.client_id
          FROM (SELECT d.restaurant_id, d.client_id, count(*) AS cnt
                  FROM d GROUP BY d.restaurant_id, d.client_id) x
         ORDER BY x.restaurant_id, x.cnt DESC
    ),
    bp AS (
        SELECT DISTINCT ON (x.restaurant_id) x.restaurant_id, x.product_id
          FROM (SELECT d.restaurant_id, os.product_id, sum(os.quantity) AS qty
                  FROM d JOIN order_structure os ON os.order_id = d.order_id
                 GROUP BY d.restaurant_id, os.product_id) x
         ORDER BY x.restaurant_id, x.qty DESC
    )
    SELECT r.restaurant_name,
           pr.product_name,
           COALESCE(rt.total_sum, 0),
           round(COALESCE(rt.avg_sum, 0), 2),
           cl.login
      FROM restaurant r
      LEFT JOIN rt ON rt.restaurant_id = r.restaurant_id
      LEFT JOIN bu ON bu.restaurant_id = r.restaurant_id
      LEFT JOIN client cl ON cl.client_id = bu.client_id
      LEFT JOIN bp ON bp.restaurant_id = r.restaurant_id
      LEFT JOIN product pr ON pr.product_id = bp.product_id
     ORDER BY r.restaurant_name;
$$;

-- ---------------------------------------------------------------------
-- FOOD-108. Отчёт "сколько денег" (BR-11.9). Месяц заказа — по delivery_timestamp.
-- Непрерывная серия месяцев — рекурсивный CTE; prev_commission — LAG.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW how_much_money AS
WITH RECURSIVE bounds AS (
    SELECT date_trunc('month', min(o.delivery_timestamp)) AS first_m,
           date_trunc('month', max(o.delivery_timestamp)) AS last_m
      FROM "order" o
     WHERE o.status = 'доставлен'
),
months AS (
    SELECT b.first_m AS m FROM bounds b WHERE b.first_m IS NOT NULL
    UNION ALL
    SELECT mm.m + interval '1 month'
      FROM months mm JOIN bounds b ON mm.m < b.last_m
),
sales AS (
    SELECT date_trunc('month', o.delivery_timestamp) AS m,
           sum(o.order_amount) AS s_no,
           sum(o.total_amount) AS s_with
      FROM "order" o
     WHERE o.status = 'доставлен'
     GROUP BY 1
),
pay AS (
    SELECT make_timestamp(cp.year, cp.month, 1, 0, 0, 0) AS m, sum(cp.amount) AS amt
      FROM courier_pay cp
     GROUP BY 1
),
monthly AS (
    SELECT mo.m,
           COALESCE(s.s_no, 0)                         AS sum_no_commission,
           COALESCE(s.s_with, 0)                       AS sum_with_commission,
           COALESCE(s.s_with, 0) - COALESCE(s.s_no, 0) AS commission,
           COALESCE(p.amt, 0)                          AS courier_pay
      FROM months mo
      LEFT JOIN sales s ON s.m = mo.m
      LEFT JOIN pay   p ON p.m = mo.m
)
SELECT to_char(m, 'YYYY-MM')::text                      AS year_month,
       sum_no_commission::numeric                       AS sum_no_commission,
       sum_with_commission::numeric                     AS sum_with_commission,
       commission::numeric                              AS commission,
       (lag(commission) OVER (ORDER BY m))::numeric     AS prev_commission,
       (commission - lag(commission) OVER (ORDER BY m))::numeric AS commission_diff,
       courier_pay::numeric                             AS courier_pay,
       (commission - courier_pay)::numeric              AS net_profit
  FROM monthly
 ORDER BY m;
