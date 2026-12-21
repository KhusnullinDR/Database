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
    SELECT employee_id INTO v_employee_id
    FROM employees
    ORDER BY employee_id
    LIMIT 1;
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
    VALUES (v_order_id, v_product_id, 13, 100.00)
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
           (v_issue_id, v_line_id, v_reserve_3, 2); -- выдача распределена между двумя резервами

    INSERT INTO warehouse_stock(product_id, warehouse_id, quantity)
    VALUES (v_product_id, v_warehouses[1], 100),
           (v_product_id, v_warehouses[2], 100);

    SELECT COALESCE(SUM(available_quantity), 0) INTO v_before
    FROM warehouse_available_stock
    WHERE product_id = v_product_id;

    CALL release_expired_reserves(
        v_closed, v_released, TIMESTAMPTZ '2000-12-31 23:59:59+00'
    ); -- до срока: 0 резервов, 0 единиц
    IF v_closed IS DISTINCT FROM 0 OR v_released IS DISTINCT FROM 0::bigint THEN
        RAISE EXCEPTION 'До срока истечения процедура должна вернуть нули';
    END IF;

    RAISE NOTICE 'OK: до истечения срока ни один резерв не освобождён';

    BEGIN
        UPDATE reserve_issue_allocations
        SET quantity = CASE WHEN reserve_id = v_reserve_1 THEN 1 ELSE 3 END -- в третьем резерве выдано 3 из 2
        WHERE issue_id = v_issue_id AND reserve_id IN (v_reserve_1, v_reserve_3);

        CALL release_expired_reserves(
            v_closed, v_released, TIMESTAMPTZ '2001-01-01 00:00:00+00'
        ); -- ожидаем исключение и откат изменений
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('выдано больше, чем зарезервировано' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: выдача сверх резерва: %', SQLERRM;
    END;

    IF (SELECT count(*) FROM reserves
        WHERE reserve_id IN (v_reserve_1, v_reserve_2, v_reserve_3, v_reserve_4)
          AND status = 'активен') <> 4 THEN
        RAISE EXCEPTION 'При ошибке не откатились изменения статусов резервов';
    END IF;

    IF (SELECT remaining_quantity FROM reserve_balances
        WHERE reserve_id = v_reserve_3) IS DISTINCT FROM 0::bigint THEN
        RAISE EXCEPTION 'Неверное распределение выдачи не откатилось';
    END IF;

    CALL release_expired_reserves(
        v_closed, v_released, TIMESTAMPTZ '2001-01-01 00:00:00+00'
    ); -- граница: 2 резерва, 8 единиц
    IF v_closed IS DISTINCT FROM 2 OR v_released IS DISTINCT FROM 8::bigint THEN
        RAISE EXCEPTION 'Ожидалось закрыть 2 резерва и освободить 8 единиц, получено % и %',
            v_closed, v_released;
    END IF;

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

    RAISE NOTICE 'OK: закрыты два резерва, освобождено 8 единиц';

    CALL release_expired_reserves(
        v_closed, v_released, TIMESTAMPTZ '2001-01-01 00:00:00+00'
    ); -- повторный вызов не освобождает товар снова
    IF v_closed IS DISTINCT FROM 0 OR v_released IS DISTINCT FROM 0::bigint THEN
        RAISE EXCEPTION 'Повторное освобождение уже закрытых резервов';
    END IF;
    RAISE NOTICE 'OK: повторный запуск вернул нули';

    CALL release_expired_reserves(
        v_closed, v_released, TIMESTAMPTZ '2001-01-02 00:00:00+00'
    ); -- четвёртый резерв: освобождаем 1 единицу
    IF v_closed IS DISTINCT FROM 1 OR v_released IS DISTINCT FROM 1::bigint
       OR (SELECT status FROM reserves WHERE reserve_id = v_reserve_4) IS DISTINCT FROM
          'истёк'::reserve_status THEN
        RAISE EXCEPTION 'Четвёртый резерв должен освободить одну единицу';
    END IF;
    RAISE NOTICE 'OK: освобождён ещё один резерв при наступлении его срока';
    RAISE NOTICE 'Все проверки procedure_reserve пройдены';
END;
$$;

ROLLBACK; -- откатываем тестовые данные
