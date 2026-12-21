SET search_path TO citylinkory, public;

CREATE OR REPLACE PROCEDURE receive_transfer_to_pickup(
    IN p_transfer_id bigint,
    IN p_product_id bigint,
    IN p_received_quantity integer,
    IN p_employee_id bigint,
    IN p_discrepancy_note varchar,
    IN p_item_ids bigint[],
    OUT p_receipt_id bigint,
    OUT p_remaining_quantity bigint
)
LANGUAGE plpgsql
SET search_path = citylinkory, public
AS $$
DECLARE
    v_pickup_point_id bigint;
    v_sent_quantity integer;
    v_accepted_before bigint;
    v_is_serialized boolean;
    v_valid_items bigint;
    v_distinct_items bigint;
    v_total_received bigint;
BEGIN
    p_receipt_id := NULL;
    p_remaining_quantity := 0;

    IF p_received_quantity IS NULL OR p_received_quantity < 0 THEN  -- валидация входного количества
        RAISE EXCEPTION 'Принятое количество не может быть NULL или отрицательным';
    END IF;

    PERFORM 1  -- проверяем, что сотрудник существует и работает
    FROM employees e
    WHERE e.employee_id = p_employee_id AND e.status = 'работает'::employee_status;

    IF NOT FOUND THEN  -- сотрудник не найден или не в статусе "работает"
        RAISE EXCEPTION 'Сотрудник % не найден или не работает', p_employee_id;
    END IF;

    SELECT t.pickup_point_id, tl.quantity  -- получаем пункт и кол-во к приёмке + блокируем
    INTO v_pickup_point_id, v_sent_quantity
    FROM transfers t
    JOIN transfer_lines tl ON tl.transfer_id = t.transfer_id
    AND tl.product_id = p_product_id
    WHERE t.transfer_id = p_transfer_id
        AND t.direction = 'на пункт'::transfer_direction
        AND t.status IN (
            'отправлено'::transfer_status,
            'принято частично'::transfer_status
        )
    FOR UPDATE OF t;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Перемещение % не найдено или не содержит товар %', p_transfer_id, p_product_id;
    END IF;

    SELECT COALESCE(SUM(rl.received_quantity), 0)  -- сколько уже принято ранее по этому товару
    INTO v_accepted_before
    FROM transfer_receipts tr
    JOIN receipt_lines rl ON rl.receipt_id = tr.receipt_id
    WHERE tr.transfer_id = p_transfer_id AND rl.product_id = p_product_id;

    IF v_accepted_before + p_received_quantity > v_sent_quantity THEN  -- нельзя принять больше, чем отправлено
        RAISE EXCEPTION 'Нельзя принять % ед.: отправлено %, ранее принято %',
            p_received_quantity, v_sent_quantity, v_accepted_before;
    END IF;

    SELECT pc.is_serialized
    INTO v_is_serialized
    FROM products p
    JOIN product_categories pc ON pc.category_id = p.category_id
    WHERE p.product_id = p_product_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Товар % не найден', p_product_id;
    END IF;

    IF v_is_serialized THEN  -- для серийного товара проверяем переданные item_id
        IF COALESCE(cardinality(p_item_ids), 0) <> p_received_quantity THEN
            RAISE EXCEPTION 'Для серийного товара передайте % идентификаторов экземпляров', p_received_quantity;
        END IF;

        SELECT COUNT(*), COUNT(DISTINCT x.item_id)  -- проверяем, что все item_id валидны и без дублей
        INTO v_valid_items, v_distinct_items
        FROM unnest(COALESCE(p_item_ids, ARRAY[]::bigint[])) AS x(item_id)
        JOIN transfer_items ti ON ti.transfer_id = p_transfer_id
            AND ti.item_id = x.item_id
        JOIN product_items pi ON pi.item_id = x.item_id
        JOIN product_batches pb ON pb.batch_id = pi.batch_id
        WHERE pb.product_id = p_product_id AND pi.status = 'в пути'::item_status
            AND pi.warehouse_id IS NULL AND pi.pickup_point_id IS NULL;

        IF v_valid_items <> p_received_quantity OR v_distinct_items <> p_received_quantity THEN
            RAISE EXCEPTION 'Переданы неподходящие или уже принятые экземпляры товара %', p_product_id;
        END IF;
    ELSIF COALESCE(cardinality(p_item_ids), 0) <> 0 THEN  -- для несерийного товара item_ids должны быть пусты
        RAISE EXCEPTION 'Для несерийного товара список item_id не нужен';
    END IF;

    INSERT INTO transfer_receipts (  -- создаём квитанцию приёмки с уникальным номером
        receipt_number, transfer_id, employee_id, received_at
    )
    VALUES (
        'RC-' || p_transfer_id::text || '-' ||
            substr(replace(gen_random_uuid()::text, '-', ''), 1, 16),
        p_transfer_id, p_employee_id, clock_timestamp()
    )
    RETURNING receipt_id INTO p_receipt_id;

    INSERT INTO receipt_lines (  -- фиксируем строку приёмки по товару
        receipt_id, product_id, received_quantity, discrepancy_note
    )
    VALUES (
        p_receipt_id, p_product_id, p_received_quantity, p_discrepancy_note
    );

    IF v_is_serialized AND p_received_quantity > 0 THEN  -- для серийников связка с квитанцией + перевод на пункт
        INSERT INTO receipt_items (receipt_id, item_id)
        SELECT p_receipt_id, x.item_id
        FROM unnest(p_item_ids) AS x(item_id);

        UPDATE product_items
        SET warehouse_id = NULL,
            pickup_point_id = v_pickup_point_id,
            status = 'на хранении'::item_status
        WHERE item_id = ANY(p_item_ids);
    END IF;

    IF p_received_quantity > 0 THEN  -- пополняем остаток на пункте
        INSERT INTO pickup_point_stock (product_id, pickup_point_id, quantity)
        VALUES (p_product_id, v_pickup_point_id, p_received_quantity)
        ON CONFLICT (product_id, pickup_point_id)
        DO UPDATE
            SET quantity = pickup_point_stock.quantity + EXCLUDED.quantity;
    END IF;

    SELECT COALESCE(  -- считаем остаток к приёмке по всему перемещению
                SUM(tl.quantity - COALESCE(received.received_quantity, 0)),
                0
            )
    INTO p_remaining_quantity
    FROM transfer_lines tl
    LEFT JOIN (
        SELECT rl.product_id, SUM(rl.received_quantity) AS received_quantity
            FROM transfer_receipts tr
            JOIN receipt_lines rl ON rl.receipt_id = tr.receipt_id
            WHERE tr.transfer_id = p_transfer_id
            GROUP BY rl.product_id
        ) received ON received.product_id = tl.product_id
    WHERE tl.transfer_id = p_transfer_id;

    SELECT COALESCE(SUM(rl.received_quantity), 0)  -- сколько всего принято по перемещению
    INTO v_total_received
    FROM transfer_receipts tr
    JOIN receipt_lines rl ON rl.receipt_id = tr.receipt_id
    WHERE tr.transfer_id = p_transfer_id;

    IF p_remaining_quantity = 0 THEN
        UPDATE transfers
            SET status = 'принято полностью'::transfer_status
        WHERE transfer_id = p_transfer_id;
    ELSIF v_total_received > 0 THEN
        UPDATE transfers
            SET status = 'принято частично'::transfer_status
        WHERE transfer_id = p_transfer_id;
    ELSE
        UPDATE transfers
            SET status = 'отправлено'::transfer_status
        WHERE transfer_id = p_transfer_id;
    END IF;
END;
$$;