BEGIN;
SET LOCAL search_path TO citylinkory, public;

DO $$
DECLARE
    v_employee_id bigint;
    v_warehouse_id bigint;
    v_products bigint[];
    v_client_id bigint;
    v_order_id bigint;
    v_line_1 bigint;
    v_line_2 bigint;
    v_unissued_line bigint;
    v_other_order bigint;
    v_other_line bigint;
    v_return_2 bigint;
    v_issue_id bigint;
    v_return_id bigint;
    v_token text := substr(replace(gen_random_uuid()::text, '-', ''), 1, 16);
BEGIN
    SELECT employee_id INTO v_employee_id
    FROM employees
    ORDER BY employee_id
    LIMIT 1;
    SELECT warehouse_id INTO v_warehouse_id
    FROM warehouses
    ORDER BY warehouse_id
    LIMIT 1;
    SELECT array_agg(product_id ORDER BY product_id)
    INTO v_products
    FROM (
        SELECT p.product_id FROM products p
        JOIN product_categories pc ON pc.category_id = p.category_id
        WHERE NOT pc.is_serialized
        ORDER BY p.product_id LIMIT 3
    ) p;

    IF v_employee_id IS NULL OR v_warehouse_id IS NULL OR COALESCE(cardinality(v_products), 0) < 3 THEN
        RAISE EXCEPTION 'Для теста нужны сотрудник, склад и три несерийных товара';
    END IF;

    INSERT INTO private_clients(full_name, phone, status)
    VALUES ('Тест возврата ' || v_token, 'T' || v_token, 'активен')
    RETURNING private_client_id INTO v_client_id;

    INSERT INTO orders(order_number, created_at, private_client_id, employee_id, status, warehouse_id)
    VALUES ('TEST-LINES-' || v_token, TIMESTAMPTZ '2025-06-01 10:00:00+00',
            v_client_id, v_employee_id, 'создан', v_warehouse_id)
    RETURNING order_id INTO v_order_id;

    INSERT INTO order_lines(order_id, product_id, quantity, price)
    VALUES (v_order_id, v_products[1], 5, 10.00)
    RETURNING order_line_id INTO v_line_1;

    INSERT INTO order_lines(order_id, product_id, quantity, price)
    VALUES (v_order_id, v_products[2], 5, 20.00)
    RETURNING order_line_id INTO v_line_2;

    INSERT INTO order_lines(order_id, product_id, quantity, price)
    VALUES (v_order_id, v_products[3], 5, 10.00)
    RETURNING order_line_id INTO v_unissued_line; -- позиция без выдачи

    INSERT INTO orders(order_number, created_at, private_client_id, employee_id, status, warehouse_id)
    VALUES ('TEST-LINES-OTHER-' || v_token, TIMESTAMPTZ '2025-06-01 10:00:00+00',
            v_client_id, v_employee_id, 'создан', v_warehouse_id)
    RETURNING order_id INTO v_other_order;

    INSERT INTO order_lines(order_id, product_id, quantity, price)
    VALUES (v_other_order, v_products[1], 5, 10.00)
    RETURNING order_line_id INTO v_other_line; -- позиция другого заказа

    INSERT INTO order_issues(issue_number, order_id, issued_at, status)
    VALUES ('TEST-ISSUE-' || v_token, v_order_id,
            TIMESTAMPTZ '2025-06-02 10:00:00+00', 'проведён')
    RETURNING issue_id INTO v_issue_id;

    INSERT INTO issue_lines(issue_id, order_line_id, quantity)
    VALUES (v_issue_id, v_line_1, 5), (v_issue_id, v_line_2, 5);

    INSERT INTO returns(return_number, order_id, employee_id, returned_at, reason, status)
    VALUES ('TEST-RETURN-' || v_token, v_order_id, v_employee_id,
            TIMESTAMPTZ '2025-06-03 10:00:00+00', 'Тест', 'создан')
    RETURNING return_id INTO v_return_id;

    BEGIN
        INSERT INTO return_lines(return_id, order_line_id, quantity, amount, is_usable)
        VALUES (v_return_id, v_other_line, 1, 10.00, true); -- чужая позиция
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('Возврат должен относиться к выданной позиции этого заказа' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: чужая позиция: %', SQLERRM;
    END;

    BEGIN
        INSERT INTO return_lines(return_id, order_line_id, quantity, amount, is_usable)
        VALUES (v_return_id, v_unissued_line, 1, 10.00, true); -- невыданная позиция
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('Возврат должен относиться к выданной позиции этого заказа' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: невыданная позиция: %', SQLERRM;
    END;

    INSERT INTO return_lines(return_id, order_line_id, quantity, amount, is_usable)
    VALUES (v_return_id, v_line_1, 2, 20.00, true),
           (v_return_id, v_line_2, 3, 60.00, true); -- две позиции одним INSERT

    IF (SELECT count(*) FROM return_lines WHERE return_id = v_return_id) <> 2 THEN
        RAISE EXCEPTION 'Не записаны две позиции возврата';
    END IF;
    RAISE NOTICE 'OK: многострочная вставка возврата';

    INSERT INTO returns(return_number, order_id, employee_id, returned_at, reason, status)
    VALUES ('TEST-RETURN-2-' || v_token, v_order_id, v_employee_id,
            TIMESTAMPTZ '2025-06-03 11:00:00+00', 'Тест', 'создан')
    RETURNING return_id INTO v_return_2;

    BEGIN
        INSERT INTO return_lines(return_id, order_line_id, quantity, amount, is_usable)
        VALUES (v_return_2, v_line_1, 4, 40.00, true),
               (v_return_2, v_line_2, 1, 20.00, true); -- первая строка: 2 + 4 > 5, откат всего INSERT
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('Количество возврата превышает' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: атомарный запрет многострочного INSERT: %', SQLERRM;
    END;

    IF EXISTS (SELECT 1 FROM return_lines WHERE return_id = v_return_2) THEN
        RAISE EXCEPTION 'После ошибки сохранилась часть многорядной вставки';
    END IF;

    UPDATE return_lines SET quantity = 5, amount = 50.00 -- точное равенство выданному количеству
    WHERE return_id = v_return_id AND order_line_id = v_line_1;

    IF (SELECT quantity FROM return_lines
        WHERE return_id = v_return_id AND order_line_id = v_line_1) IS DISTINCT FROM 5 THEN
        RAISE EXCEPTION 'Возврат ровно 5 единиц не выполнен';
    END IF;
    RAISE NOTICE 'OK: возвращено ровно 5 из 5 выданных единиц';

    BEGIN
        UPDATE return_lines SET quantity = 6, amount = 60.00 -- превышение выданного количества
        WHERE return_id = v_return_id AND order_line_id = v_line_1;
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('Количество возврата превышает' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: превышение количества при UPDATE: %', SQLERRM;
    END;

    IF (SELECT quantity FROM return_lines
        WHERE return_id = v_return_id AND order_line_id = v_line_1) IS DISTINCT FROM 5 THEN
        RAISE EXCEPTION 'После ошибки количество изменилось';
    END IF;

    RAISE NOTICE 'Все проверки trigger_lines пройдены';
END;
$$;

ROLLBACK; -- откатываем тестовые данные
