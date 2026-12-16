BEGIN;
SET LOCAL search_path TO citylinkory, public;

DO $$
DECLARE
    v_employee_id bigint;
    v_warehouse_id bigint;
    v_product_id bigint;
    v_client_id bigint;
    v_contract_id bigint;
    v_order_1 bigint;
    v_order_2 bigint;
    v_line_2 bigint;
    v_rejected boolean := false;
    v_token text := substr(replace(gen_random_uuid()::text, '-', ''), 1, 16);
BEGIN
    SELECT employee_id INTO v_employee_id
      FROM employees
     WHERE status = 'работает'::employee_status
     ORDER BY employee_id
     LIMIT 1;

    SELECT warehouse_id INTO v_warehouse_id
      FROM warehouses
     ORDER BY warehouse_id
     LIMIT 1;

    SELECT product_id INTO v_product_id
      FROM products
     ORDER BY product_id
     LIMIT 1;

    IF v_employee_id IS NULL OR v_warehouse_id IS NULL OR v_product_id IS NULL THEN
        RAISE EXCEPTION 'Для теста нужны сотрудник, склад и товар';
    END IF;

    INSERT INTO corporate_clients(name, inn, status)
    VALUES ('Тест лимита ' || v_token, 'T' || v_token, 'активен')
    RETURNING corporate_client_id INTO v_client_id;

    INSERT INTO corporate_contracts(
        contract_number, corporate_client_id, start_date,
        payment_delay_days, discount_percent, status
    )
    VALUES ('TEST-LIMIT-' || v_token, v_client_id, DATE '2025-01-01', 30, 0, 'действует')
    RETURNING contract_id INTO v_contract_id;

    INSERT INTO credit_limits(contract_id, start_date, amount)
    VALUES (v_contract_id, DATE '2025-01-01', 100.00);

    INSERT INTO orders(order_number, created_at, contract_id, employee_id, status, warehouse_id)
    VALUES ('TEST-LIMIT-1-' || v_token, TIMESTAMPTZ '2025-06-01 10:00:00+00',
            v_contract_id, v_employee_id, 'создан', v_warehouse_id)
    RETURNING order_id INTO v_order_1;

    INSERT INTO order_lines(order_id, product_id, quantity, price)
    VALUES (v_order_1, v_product_id, 1, 50.00);

    INSERT INTO orders(order_number, created_at, contract_id, employee_id, status, warehouse_id)
    VALUES ('TEST-LIMIT-2-' || v_token, TIMESTAMPTZ '2025-06-02 10:00:00+00',
            v_contract_id, v_employee_id, 'создан', v_warehouse_id)
    RETURNING order_id INTO v_order_2;

    INSERT INTO order_lines(order_id, product_id, quantity, price)
    VALUES (v_order_2, v_product_id, 1, 51.00)
    RETURNING order_line_id INTO v_line_2;

    UPDATE orders
       SET status = 'подтверждён'::order_status
     WHERE order_id = v_order_1; -- позитивный случай: долг 50 меньше лимита 100

    BEGIN
        UPDATE orders
           SET status = 'подтверждён'::order_status
         WHERE order_id = v_order_2; -- негативный случай: общий долг 101 больше лимита
    EXCEPTION
        WHEN raise_exception THEN
            IF position('Превышение кредитного лимита' IN SQLERRM) > 0 THEN
                v_rejected := true;
            ELSE
                RAISE;
            END IF;
    END;

    IF NOT v_rejected OR (SELECT status FROM orders WHERE order_id = v_order_2) <> 'создан'::order_status THEN
        RAISE EXCEPTION 'Тест превышения лимита не пройден';
    END IF;

    UPDATE order_lines SET price = 50.00 WHERE order_line_id = v_line_2;
    UPDATE orders SET status = 'подтверждён'::order_status WHERE order_id = v_order_2; -- граница: 50 + 50 = 100

    IF (SELECT COUNT(*) FROM orders
         WHERE order_id IN (v_order_1, v_order_2)
           AND status = 'подтверждён'::order_status) <> 2 THEN
        RAISE EXCEPTION 'Заказы с суммой долга ровно в пределах лимита не подтверждены';
    END IF;

    RAISE NOTICE 'Тест trigger_limit пройден: разрешение, запрет превышения и точное равенство лимиту';
END;
$$;

ROLLBACK;
