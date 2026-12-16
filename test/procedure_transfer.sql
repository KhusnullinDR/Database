BEGIN;
SET LOCAL search_path TO citylinkory, public;

DO $$
DECLARE
    v_employee_id bigint;
    v_warehouse_id bigint;
    v_pickup_id bigint;
    v_products bigint[];
    v_transfer_id bigint;
    v_bad_transfer_id bigint;
    v_receipt_id bigint;
    v_remaining bigint;
    v_before_1 bigint;
    v_before_2 bigint;
    v_after_1 bigint;
    v_after_2 bigint;
    v_rejected boolean := false;
    v_token text := substr(replace(gen_random_uuid()::text, '-', ''), 1, 16);
BEGIN
    SELECT employee_id INTO v_employee_id
      FROM employees
     WHERE status = 'работает'::employee_status
     ORDER BY employee_id
     LIMIT 1;

    SELECT warehouse_id INTO v_warehouse_id FROM warehouses ORDER BY warehouse_id LIMIT 1;
    SELECT pickup_point_id INTO v_pickup_id FROM pickup_points ORDER BY pickup_point_id LIMIT 1;

    SELECT array_agg(product_id ORDER BY product_id)
      INTO v_products
      FROM (
          SELECT p.product_id
            FROM products p
            JOIN product_categories pc ON pc.category_id = p.category_id
           WHERE pc.is_serialized = false
           ORDER BY p.product_id
           LIMIT 2
      ) p;

    IF v_employee_id IS NULL OR v_warehouse_id IS NULL OR v_pickup_id IS NULL
       OR COALESCE(cardinality(v_products), 0) < 2 THEN
        RAISE EXCEPTION 'Для теста нужны сотрудник, склад, ПВЗ и два несерийных товара';
    END IF;

    SELECT COALESCE((SELECT quantity FROM pickup_point_stock
                      WHERE product_id = v_products[1] AND pickup_point_id = v_pickup_id), 0)
      INTO v_before_1;
    SELECT COALESCE((SELECT quantity FROM pickup_point_stock
                      WHERE product_id = v_products[2] AND pickup_point_id = v_pickup_id), 0)
      INTO v_before_2;

    INSERT INTO transfers(
        transfer_number, warehouse_id, pickup_point_id, employee_id,
        direction, sent_at, status
    )
    VALUES ('TEST-TRANSFER-' || v_token, v_warehouse_id, v_pickup_id, v_employee_id,
            'на пункт', TIMESTAMPTZ '2025-08-01 10:00:00+00', 'отправлено')
    RETURNING transfer_id INTO v_transfer_id;

    INSERT INTO transfer_lines(transfer_id, product_id, quantity)
    VALUES (v_transfer_id, v_products[1], 5),
           (v_transfer_id, v_products[2], 4);

    CALL receive_transfer_to_pickup(
        v_transfer_id, v_products[1], 2, v_employee_id,
        NULL, NULL, v_receipt_id, v_remaining
    ); -- позитивный случай: частичная приёмка

    IF v_receipt_id IS NULL OR v_remaining <> 7 THEN
        RAISE EXCEPTION 'После частичной приёмки ожидался остаток 7';
    END IF;

    CALL receive_transfer_to_pickup(
        v_transfer_id, v_products[1], 3, v_employee_id,
        NULL, NULL, v_receipt_id, v_remaining
    );

    CALL receive_transfer_to_pickup(
        v_transfer_id, v_products[2], 4, v_employee_id,
        NULL, NULL, v_receipt_id, v_remaining
    ); -- несколько товарных строк одного перемещения

    IF v_remaining <> 0 OR
       (SELECT status FROM transfers WHERE transfer_id = v_transfer_id)
           <> 'принято полностью'::transfer_status THEN
        RAISE EXCEPTION 'После полной приёмки перемещение должно быть закрыто';
    END IF;

    SELECT quantity INTO v_after_1 FROM pickup_point_stock
     WHERE product_id = v_products[1] AND pickup_point_id = v_pickup_id;
    SELECT quantity INTO v_after_2 FROM pickup_point_stock
     WHERE product_id = v_products[2] AND pickup_point_id = v_pickup_id;

    IF v_after_1 - v_before_1 <> 5 OR v_after_2 - v_before_2 <> 4 THEN
        RAISE EXCEPTION 'Остатки ПВЗ изменились на неверное количество';
    END IF;

    INSERT INTO transfers(
        transfer_number, warehouse_id, pickup_point_id, employee_id,
        direction, sent_at, status
    )
    VALUES ('TEST-TRANSFER-BAD-' || v_token, v_warehouse_id, v_pickup_id, v_employee_id,
            'на пункт', TIMESTAMPTZ '2025-08-02 10:00:00+00', 'отправлено')
    RETURNING transfer_id INTO v_bad_transfer_id;

    INSERT INTO transfer_lines(transfer_id, product_id, quantity)
    VALUES (v_bad_transfer_id, v_products[1], 2);

    BEGIN
        CALL receive_transfer_to_pickup(
            v_bad_transfer_id, v_products[1], 3, v_employee_id,
            NULL, NULL, v_receipt_id, v_remaining
        ); -- негативный случай: принимаем больше отправленного
    EXCEPTION
        WHEN raise_exception THEN
            IF position('Нельзя принять' IN SQLERRM) > 0 THEN
                v_rejected := true;
            ELSE
                RAISE;
            END IF;
    END;

    IF NOT v_rejected OR EXISTS (
        SELECT 1 FROM transfer_receipts WHERE transfer_id = v_bad_transfer_id
    ) THEN
        RAISE EXCEPTION 'Процедура не запретила приёмку сверх отправленного количества';
    END IF;

    RAISE NOTICE 'Тест procedure_transfer пройден: частичная, полная, многострочная и недопустимая приёмка';
END;
$$;

ROLLBACK;
