SET search_path TO citylinkory, public;

CREATE OR REPLACE FUNCTION check_corporate_credit_limit()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = citylinkory, public
AS $$
DECLARE
    v_limit numeric(14,2);
    v_order_total numeric(18,2);
    v_paid_amount numeric(18,2);
    v_current_debt numeric(18,2);
    v_other_debt numeric(18,2);
    v_client_id bigint;
    v_order_date date;
BEGIN
    IF NEW.status <> 'подтверждён'::order_status OR OLD.status = 'подтверждён'::order_status THEN
        RETURN NEW;
    END IF;

    IF NEW.contract_id IS NULL THEN
        RETURN NEW;
    END IF;

    SELECT COALESCE(SUM(ol.quantity * ol.price), 0)
    INTO v_order_total
    FROM order_lines ol
    WHERE ol.order_id = NEW.order_id;

    SELECT COALESCE(SUM(p.amount), 0)
    INTO v_paid_amount
    FROM payments p
    WHERE p.order_id = NEW.order_id AND p.status = 'проведён'::posting_status;

    v_current_debt := GREATEST(v_order_total - v_paid_amount, 0);

    IF v_current_debt = 0 THEN  -- заказ полностью оплачен — лимит не тратится
        RETURN NEW;
    END IF;

    SELECT cc.corporate_client_id  -- получаем клиента по договору
    INTO v_client_id
    FROM corporate_contracts cc
    WHERE cc.contract_id = NEW.contract_id
    FOR UPDATE;

    IF NOT FOUND THEN  -- договор не найден
        RAISE EXCEPTION 'Корпоративный договор % не найден', NEW.contract_id;
    END IF;

    PERFORM 1  -- блокируем клиента от параллельного подтверждения другого заказа
    FROM corporate_clients c
    WHERE c.corporate_client_id = v_client_id
    FOR UPDATE;

    v_order_date := (NEW.created_at AT TIME ZONE 'UTC')::date;  -- дата заказа для поиска действующего лимита

    SELECT cl.amount  -- берём действующий лимит на дату заказа + блокировка
    INTO v_limit
    FROM credit_limits cl
    WHERE cl.contract_id = NEW.contract_id
    AND cl.start_date <= v_order_date
    AND (cl.end_date IS NULL OR cl.end_date >= v_order_date)
    FOR UPDATE;

    IF NOT FOUND THEN  -- действующий лимит не найден
        RAISE EXCEPTION
            'Для договора % на дату % не найден действующий кредитный лимит',
            NEW.contract_id, v_order_date;
    END IF;

    SELECT COALESCE(  -- считаем долг по всем прочим активным заказам клиента
                SUM(GREATEST(order_sum.total_amount - paid_sum.paid_amount, 0)),
                0
           )
    INTO v_other_debt
    FROM orders o
    CROSS JOIN LATERAL (
        SELECT COALESCE(SUM(ol.quantity * ol.price), 0) AS total_amount
        FROM order_lines ol
        WHERE ol.order_id = o.order_id
    ) order_sum
    CROSS JOIN LATERAL (
        SELECT COALESCE(SUM(p.amount), 0) AS paid_amount
        FROM payments p
        WHERE p.order_id = o.order_id AND p.status = 'проведён'::posting_status
    ) paid_sum
    WHERE o.contract_id IN (
        SELECT cc2.contract_id
        FROM corporate_contracts cc2
        WHERE cc2.corporate_client_id = v_client_id
    )
    AND o.order_id <> NEW.order_id
    AND o.status IN (
        'подтверждён'::order_status,
        'в пути'::order_status,
        'готов к выдаче'::order_status,
        'выдан частично'::order_status,
        'закрыт'::order_status
    );

    IF v_other_debt + v_current_debt > v_limit THEN  -- проверяем, не превышаем ли лимит
        RAISE EXCEPTION
            'Превышение кредитного лимита по договору %. Лимит: %, уже занято: %, текущий долг: %, всего: %',
            NEW.contract_id,
            v_limit,
            v_other_debt,
            v_current_debt,
            v_other_debt + v_current_debt;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_orders_credit_limit ON orders;

CREATE TRIGGER trg_orders_credit_limit  -- триггер на смену статуса заказа, построчно
BEFORE UPDATE OF status ON orders
FOR EACH ROW
EXECUTE FUNCTION check_corporate_credit_limit();