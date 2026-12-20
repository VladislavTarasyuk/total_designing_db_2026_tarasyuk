-- =====================================================================
-- Триггеры: целостность, рейтинг (FOOD-105), статус оплаты (BR-8.7)
-- =====================================================================
SET search_path = tarasyuk_food, exts, public;

-- ---------------------------------------------------------------------
-- BR-9.2: отзыв только на то, что есть в заказе
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION review_check() RETURNS trigger
LANGUAGE plpgsql SET search_path = tarasyuk_food, exts, public AS $$
BEGIN
    IF NEW.entity_type = 'заказ' THEN
        IF NEW.entity_id <> NEW.order_id THEN
            RAISE EXCEPTION 'Отзыв на заказ должен ссылаться на сам заказ %', NEW.order_id
                USING ERRCODE = 'check_violation';
        END IF;
    ELSIF NEW.entity_type = 'ресторан' THEN
        IF NOT EXISTS (SELECT 1 FROM "order" o
                       WHERE o.order_id = NEW.order_id AND o.restaurant_id = NEW.entity_id) THEN
            RAISE EXCEPTION 'Ресторан % не относится к заказу %', NEW.entity_id, NEW.order_id
                USING ERRCODE = 'check_violation';
        END IF;
    ELSE  -- блюдо
        IF NOT EXISTS (SELECT 1 FROM order_structure os
                       WHERE os.order_id = NEW.order_id AND os.product_id = NEW.entity_id) THEN
            RAISE EXCEPTION 'Блюдо % отсутствует в заказе %', NEW.entity_id, NEW.order_id
                USING ERRCODE = 'check_violation';
        END IF;
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_review_check
    BEFORE INSERT OR UPDATE ON review
    FOR EACH ROW EXECUTE FUNCTION review_check();

-- ---------------------------------------------------------------------
-- BR-7.3: все блюда заказа — из ресторана заказа
-- (триггер, а не доп. столбец restaurant_id в order_structure — чтобы не нарушить 3НФ)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION order_structure_check() RETURNS trigger
LANGUAGE plpgsql SET search_path = tarasyuk_food, exts, public AS $$
BEGIN
    IF NOT EXISTS (SELECT 1
                   FROM "order" o
                   JOIN product p ON p.restaurant_id = o.restaurant_id
                   WHERE o.order_id = NEW.order_id AND p.product_id = NEW.product_id) THEN
        RAISE EXCEPTION 'Блюдо % не принадлежит ресторану заказа %', NEW.product_id, NEW.order_id
            USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_order_structure_check
    BEFORE INSERT OR UPDATE ON order_structure
    FOR EACH ROW EXECUTE FUNCTION order_structure_check();

-- ---------------------------------------------------------------------
-- FOOD-105: пересчёт рейтинга. Вся логика — внутри rating_change(), без вспомогательных функций.
-- Срабатывает AFTER INSERT/UPDATE/DELETE на review для каждой строки.
-- OLD — сущность до изменения (UPDATE/DELETE), NEW — после (INSERT/UPDATE): пересчитываем обе,
-- чтобы смена entity_type / entity_id / rating у отзыва обновила все затронутые рейтинги.
-- 'заказ' — агрегата нет (BR-9.6). Нет отзывов -> AVG = NULL -> rating = NULL (BR-9.7).
-- Рекурсии нет: триггер меняет product/restaurant, а не review.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION rating_change() RETURNS trigger
LANGUAGE plpgsql SET search_path = tarasyuk_food, exts, public AS $$
BEGIN
    IF TG_OP IN ('UPDATE', 'DELETE') THEN
        IF OLD.entity_type = 'блюдо' THEN
            UPDATE product
               SET rating = (SELECT avg(r.rating) FROM review r
                              WHERE r.entity_type = 'блюдо' AND r.entity_id = OLD.entity_id)
             WHERE product_id = OLD.entity_id;
        ELSIF OLD.entity_type = 'ресторан' THEN
            UPDATE restaurant
               SET rating = (SELECT avg(r.rating) FROM review r
                              WHERE r.entity_type = 'ресторан' AND r.entity_id = OLD.entity_id)
             WHERE restaurant_id = OLD.entity_id;
        END IF;
    END IF;

    IF TG_OP IN ('INSERT', 'UPDATE') THEN
        IF NEW.entity_type = 'блюдо' THEN
            UPDATE product
               SET rating = (SELECT avg(r.rating) FROM review r
                              WHERE r.entity_type = 'блюдо' AND r.entity_id = NEW.entity_id)
             WHERE product_id = NEW.entity_id;
        ELSIF NEW.entity_type = 'ресторан' THEN
            UPDATE restaurant
               SET rating = (SELECT avg(r.rating) FROM review r
                              WHERE r.entity_type = 'ресторан' AND r.entity_id = NEW.entity_id)
             WHERE restaurant_id = NEW.entity_id;
        END IF;
    END IF;

    RETURN NULL;   -- AFTER-триггер: возвращаемое значение игнорируется
END $$;

CREATE TRIGGER trg_rating_change
    AFTER INSERT OR UPDATE OR DELETE ON review
    FOR EACH ROW EXECUTE FUNCTION rating_change();

-- ---------------------------------------------------------------------
-- BR-8.7: агрегированный статус оплаты заказа по попыткам
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION payment_sync_order_status() RETURNS trigger
LANGUAGE plpgsql SET search_path = tarasyuk_food, exts, public AS $$
DECLARE
    v_order uuid;
BEGIN
    FOR v_order IN
        SELECT DISTINCT x FROM unnest(ARRAY[
            CASE WHEN TG_OP IN ('UPDATE','DELETE') THEN OLD.order_id END,
            CASE WHEN TG_OP IN ('INSERT','UPDATE') THEN NEW.order_id END]) AS x
        WHERE x IS NOT NULL
    LOOP
        UPDATE "order" o
           SET pay_status = (
               SELECT CASE
                        WHEN count(*) = 0                      THEN 'ожидает'::order_pay_status
                        WHEN bool_or(p.status = 'успех')       THEN 'оплачен'::order_pay_status
                        WHEN bool_or(p.status = 'в_обработке') THEN 'ожидает'::order_pay_status
                        ELSE 'ошибка'::order_pay_status
                      END
               FROM payment p WHERE p.order_id = v_order)
         WHERE o.order_id = v_order;
    END LOOP;
    RETURN NULL;
END $$;

CREATE TRIGGER trg_payment_sync_order_status
    AFTER INSERT OR UPDATE OR DELETE ON payment
    FOR EACH ROW EXECUTE FUNCTION payment_sync_order_status();

-- ---------------------------------------------------------------------
-- Документация к триггерным функциям (их нет в ТЗ, поэтому описаны явно; подробнее — constraints.md)
-- ---------------------------------------------------------------------
COMMENT ON FUNCTION review_check() IS
  'BEFORE INSERT/UPDATE review: entity_id обязан соответствовать entity_type и относиться к заказу order_id (BR-9.1, BR-9.2). Полиморфную ссылку обычным FK не выразить.';
COMMENT ON FUNCTION order_structure_check() IS
  'BEFORE INSERT/UPDATE order_structure: блюдо принадлежит ресторану заказа (BR-7.3). Триггер вместо копии restaurant_id в order_structure, чтобы не нарушать 3НФ.';
COMMENT ON FUNCTION rating_change() IS
  'AFTER INSERT/UPDATE/DELETE review: пересчитывает product.rating / restaurant.rating как AVG(review.rating); при отсутствии отзывов NULL (FOOD-105, BR-9.6, BR-9.7).';
COMMENT ON FUNCTION payment_sync_order_status() IS
  'AFTER INSERT/UPDATE/DELETE payment: пересчитывает order.pay_status по попыткам оплаты (BR-8.7).';
