-- =====================================================================
-- FOOD-106 get_statistic(), FOOD-108 how_much_money
-- =====================================================================
SET search_path = tarasyuk_food, exts, public;

-- ---------------------------------------------------------------------
-- FOOD-106. Статистика по ресторанам (контракт с бэкендом: имена колонок менять нельзя, BR-13.2)
-- Оптимизация (BR-11.8): без оконных функций, без коррелированных подзапросов;
--   "order" читается дважды по разным задачам (клиенты+суммы / блюда), DISTINCT ON вместо ROW_NUMBER.
--   Итоги ресторана считаются из уже сгруппированного rc, а не новым сканом заказов.
-- best_user = client.login (BR-2.6).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION get_statistic()
RETURNS TABLE (restaurant_name   varchar,
               best_product_name varchar,
               total_amount      numeric,
               avg_amount        numeric,
               best_user         varchar)
LANGUAGE sql STABLE SET search_path = tarasyuk_food, exts, public AS $$
    WITH rc AS (                      -- по паре ресторан+клиент: число доставленных заказов и сумма
        SELECT o.restaurant_id, o.client_id, count(*) AS cnt, sum(o.total_amount) AS amt
          FROM "order" o
         WHERE o.status = 'доставлен'
         GROUP BY o.restaurant_id, o.client_id
    ),
    rt AS (                           -- итоги по ресторану
        SELECT rc.restaurant_id, sum(rc.amt) AS total_sum, sum(rc.amt) / sum(rc.cnt) AS avg_sum
          FROM rc GROUP BY rc.restaurant_id
    ),
    bu AS (                           -- лучший клиент (при равенстве — случайный)
        SELECT DISTINCT ON (rc.restaurant_id) rc.restaurant_id, rc.client_id
          FROM rc
         ORDER BY rc.restaurant_id, rc.cnt DESC, random()
    ),
    bp AS (                           -- самое покупаемое блюдо (при равенстве — случайное)
        SELECT DISTINCT ON (q.restaurant_id) q.restaurant_id, q.product_id
          FROM (SELECT p.restaurant_id, os.product_id, sum(os.quantity) AS qty
                  FROM order_structure os
                  JOIN "order" o ON o.order_id = os.order_id AND o.status = 'доставлен'
                  JOIN product p ON p.product_id = os.product_id
                 GROUP BY p.restaurant_id, os.product_id) q
         ORDER BY q.restaurant_id, q.qty DESC, random()
    )
    SELECT r.name,
           pr.name,
           COALESCE(rt.total_sum, 0),
           round(COALESCE(rt.avg_sum, 0), 2),
           cl.login
      FROM restaurant r
      LEFT JOIN rt ON rt.restaurant_id = r.restaurant_id
      LEFT JOIN bu ON bu.restaurant_id = r.restaurant_id
      LEFT JOIN client cl ON cl.client_id = bu.client_id
      LEFT JOIN bp ON bp.restaurant_id = r.restaurant_id
      LEFT JOIN product pr ON pr.product_id = bp.product_id
     ORDER BY r.name;
$$;

-- ---------------------------------------------------------------------
-- FOOD-108. Отчёт "сколько денег" (BR-11.9). Месяц заказа — по delivered_at.
-- Непрерывная серия месяцев — рекурсивный CTE; prev_commission — LAG.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW how_much_money AS
WITH RECURSIVE bounds AS (
    SELECT date_trunc('month', min(o.delivered_at)) AS first_m,
           date_trunc('month', max(o.delivered_at)) AS last_m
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
    SELECT date_trunc('month', o.delivered_at) AS m,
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
