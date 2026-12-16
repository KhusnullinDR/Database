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
    v_issue_id bigint;
    v_return_id bigint;
    v_rejected boolean := false;
    v_token text := substr(replace(gen_random_uuid()::text, '-', ''), 1, 16);
BEGIN
    SELECT employee_id INTO v_employee_id FROM employees ORDER BY employee_id LIMIT 1;
    SELECT warehouse_id INTO v_warehouse_id FROM warehouses ORDER BY warehouse_id LIMIT 1;
    SELECT array_agg(product_id ORDER BY product_id)
      INTO v_products
      FROM (SELECT product_id FROM products ORDER BY product_id LIMIT 2) p;

    IF v_employee_id IS NULL OR v_warehouse_id IS NULL OR COALESCE(cardinality(v_products), 0) < 2 THEN
        RAISE EXCEPTION 'Для теста нужны сотрудник, склад и два товара';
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

    INSERT INTO return_lines(return_id, order_line_id, quantity, amount, is_usable)
    VALUES (v_return_id, v_line_1, 2, 20.00, true),
           (v_return_id, v_line_2, 3, 60.00, true); -- несколько строк одним INSERT

    UPDATE return_lines
       SET quantity = 5, amount = 50.00
     WHERE return_id = v_return_id AND order_line_id = v_line_1; -- граничное значение: выдано ровно 5

    BEGIN
        UPDATE return_lines
           SET quantity = 6, amount = 60.00
         WHERE return_id = v_return_id AND order_line_id = v_line_1; -- негативный случай
    EXCEPTION
        WHEN raise_exception THEN
            IF position('Количество возврата превышает' IN SQLERRM) > 0 THEN
                v_rejected := true;
            ELSE
                RAISE;
            END IF;
    END;

    IF NOT v_rejected OR (SELECT quantity FROM return_lines
                           WHERE return_id = v_return_id AND order_line_id = v_line_1) <> 5 THEN
        RAISE EXCEPTION 'Тест превышения количества возврата не пройден';
    END IF;

    RAISE NOTICE 'Тест trigger_lines пройден: многострочная вставка, точное количество и запрет превышения';
END;
$$;

ROLLBACK;
