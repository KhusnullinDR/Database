BEGIN;
SET LOCAL search_path TO citylinkory, public;

DO $$
DECLARE
    v_employee_id bigint;
    v_warehouse_id bigint;
    v_pickup_id bigint;
    v_products bigint[];
    v_serial_product bigint;
    v_batch_id bigint;
    v_items bigint[];
    v_transfer_id bigint;
    v_receipt_id bigint;
    v_remaining bigint;
    v_before_1 bigint;
    v_before_2 bigint;
    v_before_serial bigint;
    v_token text := substr(replace(gen_random_uuid()::text, '-', ''), 1, 16);
BEGIN
    SELECT employee_id INTO v_employee_id
    FROM employees
    WHERE status = 'работает'
    ORDER BY employee_id
    LIMIT 1;
    SELECT warehouse_id INTO v_warehouse_id
    FROM warehouses
    ORDER BY warehouse_id
    LIMIT 1;
    SELECT pickup_point_id INTO v_pickup_id
    FROM pickup_points
    ORDER BY pickup_point_id
    LIMIT 1;

    SELECT array_agg(product_id ORDER BY product_id) INTO v_products
    FROM (
        SELECT p.product_id FROM products p
        JOIN product_categories pc ON pc.category_id = p.category_id
        WHERE NOT pc.is_serialized
        ORDER BY p.product_id LIMIT 2
    ) p;

    SELECT p.product_id, pb.batch_id INTO v_serial_product, v_batch_id
    FROM products p
    JOIN product_categories pc ON pc.category_id = p.category_id
    JOIN product_batches pb ON pb.product_id = p.product_id
    WHERE pc.is_serialized
    ORDER BY p.product_id, pb.batch_id LIMIT 1;

    IF v_employee_id IS NULL OR v_warehouse_id IS NULL OR v_pickup_id IS NULL
       OR COALESCE(cardinality(v_products), 0) < 2 OR v_batch_id IS NULL THEN
        RAISE EXCEPTION 'Для теста нужны сотрудник, склад, ПВЗ, два несерийных товара и серийная партия';
    END IF;

    WITH new_items AS ( -- два экземпляра в пути
        INSERT INTO product_items(serial_number, batch_id, status)
        VALUES ('TEST-RC-' || v_token || '-1', v_batch_id, 'в пути'),
               ('TEST-RC-' || v_token || '-2', v_batch_id, 'в пути')
        RETURNING item_id
    )
    SELECT array_agg(item_id ORDER BY item_id) INTO v_items FROM new_items;

    SELECT COALESCE((SELECT quantity FROM pickup_point_stock
        WHERE product_id = v_products[1] AND pickup_point_id = v_pickup_id), 0)
    INTO v_before_1; -- остаток ПВЗ до приёмки
    SELECT COALESCE((SELECT quantity FROM pickup_point_stock
        WHERE product_id = v_products[2] AND pickup_point_id = v_pickup_id), 0)
    INTO v_before_2;
    SELECT COALESCE((SELECT quantity FROM pickup_point_stock
        WHERE product_id = v_serial_product AND pickup_point_id = v_pickup_id), 0)
    INTO v_before_serial;

    INSERT INTO transfers(transfer_number, warehouse_id, pickup_point_id, employee_id,
                          direction, sent_at, status)
    VALUES ('TEST-RC-' || v_token, v_warehouse_id, v_pickup_id, v_employee_id,
            'на пункт', TIMESTAMPTZ '2025-08-01 10:00:00+00', 'отправлено')
    RETURNING transfer_id INTO v_transfer_id;

    INSERT INTO transfer_lines(transfer_id, product_id, quantity)
    VALUES (v_transfer_id, v_products[1], 5),
           (v_transfer_id, v_products[2], 4),
           (v_transfer_id, v_serial_product, 2); -- отправлено 5 + 4 + 2 единиц

    INSERT INTO transfer_items(transfer_id, item_id)
    VALUES (v_transfer_id, v_items[1]), (v_transfer_id, v_items[2]);

    BEGIN
        CREATE TEMP TABLE products (LIKE citylinkory.products) ON COMMIT DROP; -- имитация отсутствующего товара

        CALL receive_transfer_to_pickup(
            v_transfer_id, v_products[1], 1, v_employee_id,
            NULL, NULL, v_receipt_id, v_remaining
        );
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF SQLERRM <> format('Товар %s не найден', v_products[1]) THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: защитная ветка отсутствия товара (временная таблица): %', SQLERRM;
    END;

    BEGIN
        CALL receive_transfer_to_pickup(
            v_transfer_id, v_products[1], NULL, v_employee_id,
            NULL, NULL, v_receipt_id, v_remaining
        ); -- недопустимый NULL
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('Принятое количество не может быть NULL или отрицательным' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: NULL вместо количества: %', SQLERRM;
    END;

    BEGIN
        CALL receive_transfer_to_pickup(
            v_transfer_id, v_products[1], -1, v_employee_id,
            NULL, NULL, v_receipt_id, v_remaining
        ); -- отрицательное количество
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('Принятое количество не может быть NULL или отрицательным' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: отрицательное количество: %', SQLERRM;
    END;

    BEGIN
        CALL receive_transfer_to_pickup(
            v_transfer_id, v_products[1], 1, -1,
            NULL, NULL, v_receipt_id, v_remaining
        ); -- сотрудник отсутствует
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('не найден или не работает' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: неизвестный сотрудник: %', SQLERRM;
    END;

    BEGIN
        CALL receive_transfer_to_pickup(
            -1, v_products[1], 1, v_employee_id,
            NULL, NULL, v_receipt_id, v_remaining
        ); -- несуществующее перемещение
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('не найдено или не содержит товар' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: несуществующее перемещение: %', SQLERRM;
    END;

    BEGIN
        CALL receive_transfer_to_pickup(
            v_transfer_id, -1, 1, v_employee_id,
            NULL, NULL, v_receipt_id, v_remaining
        ); -- товар не входит в перемещение
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('не найдено или не содержит товар' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: товар отсутствует в перемещении: %', SQLERRM;
    END;

    BEGIN
        CALL receive_transfer_to_pickup(
            v_transfer_id, v_products[1], 6, v_employee_id,
            NULL, NULL, v_receipt_id, v_remaining
        ); -- попытка принять 6 из 5
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('Нельзя принять' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: приёмка сверх отправленного: %', SQLERRM;
    END;

    BEGIN
        CALL receive_transfer_to_pickup(
            v_transfer_id, v_serial_product, 2, v_employee_id,
            NULL, ARRAY[v_items[1]], v_receipt_id, v_remaining
        ); -- один ID вместо двух
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('Для серийного товара передайте' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: неверное количество серийных ID: %', SQLERRM;
    END;

    BEGIN
        CALL receive_transfer_to_pickup(
            v_transfer_id, v_serial_product, 2, v_employee_id,
            NULL, ARRAY[v_items[1], v_items[1]], v_receipt_id, v_remaining
        ); -- дубликат ID
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('Переданы неподходящие или уже принятые экземпляры' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: дублирование серийного ID: %', SQLERRM;
    END;

    BEGIN
        CALL receive_transfer_to_pickup(
            v_transfer_id, v_serial_product, 1, v_employee_id,
            NULL, ARRAY[-1::bigint], v_receipt_id, v_remaining
        ); -- несуществующий экземпляр
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('Переданы неподходящие или уже принятые экземпляры' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: несуществующий серийный ID: %', SQLERRM;
    END;

    BEGIN
        CALL receive_transfer_to_pickup(
            v_transfer_id, v_products[1], 1, v_employee_id,
            NULL, ARRAY[v_items[1]], v_receipt_id, v_remaining
        ); -- несерийный товар не требует ID
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('Для несерийного товара список item_id не нужен' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: лишний список ID для несерийного товара: %', SQLERRM;
    END;

    IF EXISTS (SELECT 1 FROM transfer_receipts WHERE transfer_id = v_transfer_id)
       OR (SELECT status FROM transfers WHERE transfer_id = v_transfer_id) IS DISTINCT FROM
          'отправлено'::transfer_status THEN
        RAISE EXCEPTION 'Ошибочные вызовы оставили приёмку или изменили статус';
    END IF;

    CALL receive_transfer_to_pickup(
        v_transfer_id, v_products[1], 2, v_employee_id,
        NULL, NULL, v_receipt_id, v_remaining
    ); -- частичная приёмка, остаток 9

    IF v_receipt_id IS NULL OR v_remaining IS DISTINCT FROM 9::bigint
       OR (SELECT status FROM transfers WHERE transfer_id = v_transfer_id) IS DISTINCT FROM
          'принято частично'::transfer_status
       OR (SELECT quantity FROM pickup_point_stock
           WHERE product_id = v_products[1] AND pickup_point_id = v_pickup_id)
           IS DISTINCT FROM (v_before_1 + 2) THEN
        RAISE EXCEPTION 'Частичная приёмка выполнена неверно';
    END IF;
    RAISE NOTICE 'OK: приняты 2 единицы, осталось 9';

    BEGIN
        CALL receive_transfer_to_pickup(
            v_transfer_id, v_products[1], 4, v_employee_id,
            NULL, NULL, v_receipt_id, v_remaining
        ); -- с учётом прошлой приёмки: 2 + 4 > 5
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('Нельзя принять' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: превышение с учётом предыдущей приёмки: %', SQLERRM;
    END;

    CALL receive_transfer_to_pickup(
        v_transfer_id, v_products[1], 3, v_employee_id,
        NULL, NULL, v_receipt_id, v_remaining
    );
    CALL receive_transfer_to_pickup(
        v_transfer_id, v_products[2], 4, v_employee_id,
        NULL, NULL, v_receipt_id, v_remaining
    ); -- завершена приёмка несерийных товаров

    IF v_remaining IS DISTINCT FROM 2::bigint THEN
        RAISE EXCEPTION 'После приёмки несерийных товаров должно остаться 2';
    END IF;

    CALL receive_transfer_to_pickup(
        v_transfer_id, v_serial_product, 1, v_employee_id,
        NULL, ARRAY[v_items[1]], v_receipt_id, v_remaining
    ); -- приёмка первого серийного экземпляра

    IF v_remaining IS DISTINCT FROM 1::bigint
       OR NOT EXISTS (SELECT 1 FROM receipt_items
                      WHERE receipt_id = v_receipt_id AND item_id = v_items[1])
       OR NOT EXISTS (SELECT 1 FROM product_items
                      WHERE item_id = v_items[1] AND status = 'на хранении'
                        AND pickup_point_id = v_pickup_id AND warehouse_id IS NULL) THEN
        RAISE EXCEPTION 'Серийный экземпляр не принят или не перемещён в ПВЗ';
    END IF;
    RAISE NOTICE 'OK: серийный экземпляр принят и находится в ПВЗ';

    BEGIN
        CALL receive_transfer_to_pickup(
            v_transfer_id, v_serial_product, 1, v_employee_id,
            NULL, ARRAY[v_items[1]], v_receipt_id, v_remaining
        ); -- повторная приёмка того же экземпляра
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('Переданы неподходящие или уже принятые экземпляры' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: повторная приёмка серийного экземпляра: %', SQLERRM;
    END;

    CALL receive_transfer_to_pickup(
        v_transfer_id, v_serial_product, 1, v_employee_id,
        NULL, ARRAY[v_items[2]], v_receipt_id, v_remaining
    ); -- полная приёмка перемещения

    IF v_remaining IS DISTINCT FROM 0::bigint
       OR (SELECT status FROM transfers WHERE transfer_id = v_transfer_id) IS DISTINCT FROM
          'принято полностью'::transfer_status
       OR (SELECT count(*) FROM product_items WHERE item_id = ANY(v_items)
           AND status = 'на хранении' AND pickup_point_id = v_pickup_id
           AND warehouse_id IS NULL) <> 2
       OR (SELECT count(*) FROM transfer_receipts tr JOIN receipt_items ri USING (receipt_id)
           WHERE tr.transfer_id = v_transfer_id AND ri.item_id = ANY(v_items)) <> 2 THEN
        RAISE EXCEPTION 'Полная приёмка выполнена неверно';
    END IF;

    IF (SELECT quantity FROM pickup_point_stock
        WHERE product_id = v_products[1] AND pickup_point_id = v_pickup_id)
           IS DISTINCT FROM (v_before_1 + 5)
       OR (SELECT quantity FROM pickup_point_stock
           WHERE product_id = v_products[2] AND pickup_point_id = v_pickup_id)
           IS DISTINCT FROM (v_before_2 + 4)
       OR (SELECT quantity FROM pickup_point_stock
           WHERE product_id = v_serial_product AND pickup_point_id = v_pickup_id)
           IS DISTINCT FROM (v_before_serial + 2) THEN
        RAISE EXCEPTION 'Остатки ПВЗ увеличились на неверное количество';
    END IF;
    RAISE NOTICE 'OK: завершено перемещение, остатки ПВЗ увеличились на 5, 4 и 2';

    BEGIN
        CALL receive_transfer_to_pickup(
            v_transfer_id, v_products[1], 0, v_employee_id,
            NULL, NULL, v_receipt_id, v_remaining
        ); -- закрытое перемещение принимать нельзя
        RAISE EXCEPTION 'Тест не пройден: ожидалось исключение';
    EXCEPTION
        WHEN raise_exception THEN
            IF position('не найдено или не содержит товар' IN SQLERRM) = 0 THEN
                RAISE;
            END IF;
            RAISE NOTICE 'OK: приёмка закрытого перемещения: %', SQLERRM;
    END;

    RAISE NOTICE 'Все проверки procedure_transfer пройдены';
END;
$$;

ROLLBACK; -- откатываем тестовые данные
