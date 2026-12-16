BEGIN;
SET LOCAL search_path TO citylinkory, public;

DO $$
DECLARE
    v_employee_id bigint;
    v_warehouses bigint[];
    v_category_id bigint;
    v_product_id bigint;
    v_client_id bigint;
    v_order_id bigint;
    v_line_id bigint;
    v_issue_id bigint;
    v_reserve_1 bigint;
    v_reserve_2 bigint;
    v_reserve_3 bigint;
    v_reserve_4 bigint;
    v_closed integer;
    v_released bigint;
    v_before bigint;
    v_after bigint;
    v_token text := substr(replace(gen_random_uuid()::text, '-', ''), 1, 16);
BEGIN
    SELECT employee_id INTO v_employee_id FROM employees ORDER BY employee_id LIMIT 1;
    SELECT array_agg(warehouse_id ORDER BY warehouse_id)
      INTO v_warehouses
      FROM (SELECT warehouse_id FROM warehouses ORDER BY warehouse_id LIMIT 2) w;
    SELECT category_id INTO v_category_id
      FROM product_categories
     WHERE is_serialized = false
     ORDER BY category_id
     LIMIT 1;

    IF v_employee_id IS NULL OR COALESCE(cardinality(v_warehouses), 0) < 2
       OR v_category_id IS NULL THEN
        RAISE EXCEPTION 'Для теста нужны сотрудник, два склада и несерийная категория';
    END IF;

    INSERT INTO products(sku, name, category_id, status)
    VALUES ('TEST-RSV-' || v_token, 'Товар для теста резервов ' || v_token,
            v_category_id, 'в продаже')
    RETURNING product_id INTO v_product_id;

    INSERT INTO private_clients(full_name, phone, status)
    VALUES ('Тест резервов ' || v_token, 'T' || v_token, 'активен')
    RETURNING private_client_id INTO v_client_id;

    INSERT INTO orders(order_number, created_at, private_client_id, employee_id, status, warehouse_id)
    VALUES ('TEST-RESERVE-' || v_token, TIMESTAMPTZ '2000-12-01 10:00:00+00',
            v_client_id, v_employee_id, 'создан', v_warehouses[1])
    RETURNING order_id INTO v_order_id;

    INSERT INTO order_lines(order_id, product_id, quantity, price)
    VALUES (v_order_id, v_product_id, 10, 100.00)
    RETURNING order_line_id INTO v_line_id;

    INSERT INTO order_issues(issue_number, order_id, issued_at, status)
    VALUES ('TEST-RESERVE-ISSUE-' || v_token, v_order_id,
            TIMESTAMPTZ '2000-12-15 10:00:00+00', 'проведён')
    RETURNING issue_id INTO v_issue_id;

    INSERT INTO issue_lines(issue_id, order_line_id, quantity)
    VALUES (v_issue_id, v_line_id, 4);

    INSERT INTO reserves(order_line_id, warehouse_id, quantity, created_at, expires_at, status)
    VALUES (v_line_id, v_warehouses[1], 5,
            TIMESTAMPTZ '2000-12-01 10:00:00+00', TIMESTAMPTZ '2001-01-01 00:00:00+00', 'активен')
    RETURNING reserve_id INTO v_reserve_1;

    INSERT INTO reserves(order_line_id, warehouse_id, quantity, created_at, expires_at, status)
    VALUES (v_line_id, v_warehouses[2], 5,
            TIMESTAMPTZ '2000-12-01 10:00:00+00', TIMESTAMPTZ '2001-01-01 00:00:00+00', 'активен')
    RETURNING reserve_id INTO v_reserve_2;

    INSERT INTO reserves(order_line_id, warehouse_id, quantity, created_at, expires_at, status)
    VALUES (v_line_id, v_warehouses[1], 2,
            TIMESTAMPTZ '2000-12-01 10:00:00+00', TIMESTAMPTZ '2001-01-01 00:00:00+00', 'активен')
    RETURNING reserve_id INTO v_reserve_3;

    INSERT INTO reserves(order_line_id, warehouse_id, quantity, created_at, expires_at, status)
    VALUES (v_line_id, v_warehouses[2], 1,
            TIMESTAMPTZ '2000-12-01 10:00:00+00', TIMESTAMPTZ '2001-01-02 00:00:00+00', 'активен')
    RETURNING reserve_id INTO v_reserve_4;

    INSERT INTO reserve_issue_allocations(issue_id, order_line_id, reserve_id, quantity)
    VALUES (v_issue_id, v_line_id, v_reserve_1, 2),
           (v_issue_id, v_line_id, v_reserve_3, 2); -- одна выдача использовала два резерва

    INSERT INTO warehouse_stock(product_id, warehouse_id, quantity)
    VALUES (v_product_id, v_warehouses[1], 100),
           (v_product_id, v_warehouses[2], 100);

    SELECT COALESCE(SUM(available_quantity), 0) INTO v_before
      FROM warehouse_available_stock
     WHERE product_id = v_product_id;

    CALL release_expired_reserves(v_closed, v_released, TIMESTAMPTZ '2000-12-31 23:59:59+00');
    IF v_closed <> 0 OR v_released <> 0 THEN
        RAISE EXCEPTION 'До срока истечения процедура должна вернуть нули';
    END IF; -- негативный по смыслу случай: просроченных резервов ещё нет

    CALL release_expired_reserves(v_closed, v_released, TIMESTAMPTZ '2001-01-01 00:00:00+00');
    IF v_closed <> 2 OR v_released <> 8 THEN
        RAISE EXCEPTION 'Ожидалось закрыть 2 резерва и освободить 8 единиц, получено % и %',
            v_closed, v_released;
    END IF; -- граница срока и несколько резервов одной позиции

    IF (SELECT status FROM reserves WHERE reserve_id = v_reserve_3) <> 'активен'::reserve_status
       OR (SELECT status FROM reserves WHERE reserve_id = v_reserve_4) <> 'активен'::reserve_status THEN
        RAISE EXCEPTION 'Полностью выданный или ещё не просроченный резерв не должен закрываться';
    END IF;

    SELECT COALESCE(SUM(available_quantity), 0) INTO v_after
      FROM warehouse_available_stock
     WHERE product_id = v_product_id;

    IF v_after - v_before <> 8 THEN
        RAISE EXCEPTION 'Доступный остаток должен увеличиться на 8 единиц';
    END IF;

    RAISE NOTICE 'Тест procedure_reserve пройден: нулевой результат, точная граница и несколько резервов';
END;
$$;

ROLLBACK;
