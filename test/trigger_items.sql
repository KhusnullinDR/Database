BEGIN;
SET LOCAL search_path TO citylinkory, public;

DO $$
DECLARE
    v_employee_id bigint;
    v_warehouse_id bigint;
    v_client_id bigint;
    v_product_id bigint;
    v_batch_id bigint;
    v_order_id bigint;
    v_line_id bigint;
    v_issue_id bigint;
    v_return_1 bigint;
    v_return_2 bigint;
    v_items bigint[];
    v_rejected boolean := false;
    v_token text := substr(replace(gen_random_uuid()::text, '-', ''), 1, 16);
BEGIN
    SELECT employee_id INTO v_employee_id FROM employees ORDER BY employee_id LIMIT 1;
    SELECT warehouse_id INTO v_warehouse_id FROM warehouses ORDER BY warehouse_id LIMIT 1;

    SELECT p.product_id, pb.batch_id
      INTO v_product_id, v_batch_id
      FROM products p
      JOIN product_categories pc ON pc.category_id = p.category_id
      JOIN product_batches pb ON pb.product_id = p.product_id
     WHERE pc.is_serialized
     ORDER BY p.product_id, pb.batch_id
     LIMIT 1;

    IF v_employee_id IS NULL OR v_warehouse_id IS NULL OR v_product_id IS NULL THEN
        RAISE EXCEPTION 'Для теста нужен сотрудник, склад и серийный товар с партией';
    END IF;

    INSERT INTO private_clients(full_name, phone, status)
    VALUES ('Тест экземпляров ' || v_token, 'T' || v_token, 'активен')
    RETURNING private_client_id INTO v_client_id;

    WITH inserted_items AS (
        INSERT INTO product_items(serial_number, batch_id, status)
        VALUES ('TEST-' || v_token || '-1', v_batch_id, 'продан'),
               ('TEST-' || v_token || '-2', v_batch_id, 'продан'),
               ('TEST-' || v_token || '-3', v_batch_id, 'продан')
        RETURNING item_id
    )
    SELECT array_agg(item_id ORDER BY item_id) INTO v_items
      FROM inserted_items; -- сохраняем ID всех трёх экземпляров

    INSERT INTO orders(order_number, created_at, private_client_id, employee_id, status, warehouse_id)
    VALUES ('TEST-ITEMS-' || v_token, TIMESTAMPTZ '2025-07-01 10:00:00+00',
            v_client_id, v_employee_id, 'создан', v_warehouse_id)
    RETURNING order_id INTO v_order_id;

    INSERT INTO order_lines(order_id, product_id, quantity, price)
    VALUES (v_order_id, v_product_id, 3, 100.00)
    RETURNING order_line_id INTO v_line_id;

    INSERT INTO order_issues(issue_number, order_id, issued_at, status)
    VALUES ('TEST-ITEM-ISSUE-' || v_token, v_order_id,
            TIMESTAMPTZ '2025-07-02 10:00:00+00', 'проведён')
    RETURNING issue_id INTO v_issue_id;

    INSERT INTO issue_lines(issue_id, order_line_id, quantity)
    VALUES (v_issue_id, v_line_id, 3);

    INSERT INTO issue_items(issue_id, item_id)
    VALUES (v_issue_id, v_items[1]), (v_issue_id, v_items[2]), (v_issue_id, v_items[3]);

    INSERT INTO returns(return_number, order_id, employee_id, returned_at, reason, status)
    VALUES ('TEST-ITEM-RETURN-1-' || v_token, v_order_id, v_employee_id,
            TIMESTAMPTZ '2025-07-03 10:00:00+00', 'Тестовый возврат', 'создан')
    RETURNING return_id INTO v_return_1;

    INSERT INTO return_lines(return_id, order_line_id, quantity, amount, is_usable)
    VALUES (v_return_1, v_line_id, 2, 200.00, true);

    INSERT INTO return_items(return_id, item_id, issue_id)
    VALUES (v_return_1, v_items[1], v_issue_id),
           (v_return_1, v_items[2], v_issue_id); -- несколько экземпляров одним INSERT

    INSERT INTO returns(return_number, order_id, employee_id, returned_at, reason, status)
    VALUES ('TEST-ITEM-RETURN-2-' || v_token, v_order_id, v_employee_id,
            TIMESTAMPTZ '2025-07-04 10:00:00+00', 'Повторный возврат', 'создан')
    RETURNING return_id INTO v_return_2;

    INSERT INTO return_lines(return_id, order_line_id, quantity, amount, is_usable)
    VALUES (v_return_2, v_line_id, 1, 100.00, true); -- суммарно по позиции ровно 3

    BEGIN
        INSERT INTO return_items(return_id, item_id, issue_id)
        VALUES (v_return_2, v_items[1], v_issue_id); -- этот экземпляр уже возвращён
    EXCEPTION
        WHEN raise_exception THEN
            IF position('уже указан в другом действующем возврате' IN SQLERRM) > 0 THEN
                v_rejected := true;
            ELSE
                RAISE;
            END IF;
    END;

    IF NOT v_rejected OR EXISTS (SELECT 1 FROM return_items WHERE return_id = v_return_2) THEN
        RAISE EXCEPTION 'Тест повторного возврата экземпляра не пройден';
    END IF;

    RAISE NOTICE 'Тест trigger_items пройден: несколько экземпляров приняты, повторный возврат запрещён';
END;
$$;

ROLLBACK;
