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
    VALUES ('TEST-LIMIT-' || v_token, v_client_id, DATE '2024-01-01', 30, 0, 'действует')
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

    BEGIN
        UPDATE orders
        SET contract_id = -1, status = 'подтверждён' -- несуществующий договор (BEFORE UPDATE)
        WHERE order_id = v_order_1;
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('Корпоративный договор -1 не найден' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: несуществующий договор отклонён: %', SQLERRM;
    END;

    BEGIN
        UPDATE orders
        SET created_at = TIMESTAMPTZ '2024-06-01 10:00:00+00', status = 'подтверждён' -- на эту дату лимит отсутствует
        WHERE order_id = v_order_1;
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('не найден действующий кредитный лимит' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: отсутствие действующего лимита: %', SQLERRM;
    END;

    BEGIN
        UPDATE orders SET status = 'подтверждён'
        WHERE order_id IN (v_order_1, v_order_2); -- массовое подтверждение: 50 + 51 > 100
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('Превышение кредитного лимита' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: массовое подтверждение сверх лимита: %', SQLERRM;
    END;

    IF (SELECT count(*) FROM orders
        WHERE order_id IN (v_order_1, v_order_2) AND status = 'создан') <> 2 THEN
        RAISE EXCEPTION 'Неудачная операция должна полностью откатиться';
    END IF;

    UPDATE orders SET status = 'подтверждён'
    WHERE order_id = v_order_1; -- 50 < 100: разрешено

    IF (SELECT status FROM orders WHERE order_id = v_order_1) IS DISTINCT FROM
       'подтверждён'::order_status THEN
        RAISE EXCEPTION 'Первый заказ не подтверждён';
    END IF;
    RAISE NOTICE 'OK: подтверждён заказ на 50 при лимите 100';

    BEGIN
        UPDATE orders SET status = 'подтверждён'
        WHERE order_id = v_order_2; -- 50 + 51 > 100: запрещено
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('Превышение кредитного лимита' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: превышение лимита при одиночном UPDATE: %', SQLERRM;
    END;

    IF (SELECT status FROM orders WHERE order_id = v_order_2) IS DISTINCT FROM
       'создан'::order_status THEN
        RAISE EXCEPTION 'Запрещённое подтверждение изменило статус';
    END IF;

    UPDATE order_lines SET price = 50.00 WHERE order_line_id = v_line_2; -- граница: 50 + 50 = 100
    UPDATE orders SET status = 'подтверждён' WHERE order_id = v_order_2;

    IF (SELECT count(*) FROM orders
        WHERE order_id IN (v_order_1, v_order_2) AND status = 'подтверждён') <> 2 THEN
        RAISE EXCEPTION 'Заказы на сумму ровно 100 не подтверждены';
    END IF;
    RAISE NOTICE 'OK: точное равенство лимиту';

    RAISE NOTICE 'Все проверки trigger_limit пройдены';
END;
$$;

ROLLBACK; -- откатываем тестовые данные
