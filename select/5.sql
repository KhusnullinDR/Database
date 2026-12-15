DROP TABLE IF EXISTS pg_temp.transfer_matrix_2025; -- Удаление временной таблицы при повторном запуске скрипта

DO $$ -- Начало анонимного процедурного блока PL/pgSQL
DECLARE
    v_columns text; -- Объявление переменной для хранения текста динамических столбцов

BEGIN
    SELECT string_agg( -- Объединение сформированных SQL-выражений через запятую
        format( -- Формирование отдельного столбца для каждого пункта самовывоза
            'COALESCE(SUM(m.accepted_quantity) FILTER (WHERE m.pickup_point_id = %s), 0)::bigint AS %I',
            pp.pickup_point_id,
            'ПВЗ ' || pp.pickup_point_id || ' - ' || pp.name
        ),
        ', ' ORDER BY pp.pickup_point_id
    )
    INTO v_columns -- Сохранение сформированного текста столбцов в переменную
    FROM pickup_points pp;

    IF v_columns IS NULL THEN -- Проверка наличия пунктов самовывоза в базе
        RAISE EXCEPTION 'В базе отсутствуют пункты самовывоза';
    END IF;

    EXECUTE format($query$ -- Формирование и выполнение динамического SQL-запроса
        CREATE TEMP TABLE transfer_matrix_2025 AS -- Создание временной таблицы для хранения итоговой матрицы

        WITH receipt_totals AS ( -- Расчёт суммарного принятого количества и даты последней приёмки каждого перемещения
            SELECT  tr.transfer_id,
                    MAX(tr.received_at) AS last_received_at,
                    COALESCE(SUM(rl.received_quantity), 0)::bigint AS total_received
            FROM transfer_receipts tr
            LEFT JOIN receipt_lines rl ON rl.receipt_id = tr.receipt_id
            GROUP BY tr.transfer_id
        ),

        matrix_data AS ( -- Расчёт суммарного принятого количества для каждой пары склад - ПВЗ
            SELECT  t.warehouse_id,
                    t.pickup_point_id,
                    SUM(rt.total_received)::bigint AS accepted_quantity

            FROM transfers t -- Получение перемещений, по которым существуют документы приёмки
            JOIN receipt_totals rt ON rt.transfer_id = t.transfer_id

            WHERE t.direction = 'на пункт' -- Отбор перемещений со складов на пункты самовывоза
              AND rt.last_received_at >= TIMESTAMPTZ '2025-01-01 00:00:00+00' -- Проверка попадания последней приёмки в 2025 год
              AND rt.last_received_at <  TIMESTAMPTZ '2026-01-01 00:00:00+00'
              AND rt.total_received > 0 -- Исключение перемещений без фактически принятого товара

            GROUP BY t.warehouse_id, t.pickup_point_id -- Группировка перемещений по складу отправления и пункту назначения
        )

        SELECT  w.name AS "Склад", -- Формирование итоговой матрицы с названием склада в первом столбце
                %s -- Место подстановки динамически сформированных столбцов пунктов самовывоза
        FROM warehouses w -- Использование всех складов в качестве основы матрицы
        LEFT JOIN matrix_data m ON m.warehouse_id = w.warehouse_id -- Сохранение складов, по которым отсутствуют перемещения
        GROUP BY w.warehouse_id, w.name -- Формирование одной строки матрицы для каждого склада
        ORDER BY w.warehouse_id -- Сортировка по идентификатору склада при создании таблицы

    $query$, v_columns); -- Подстановка сформированных столбцов вместо %s и выполнение запроса

END $$; -- Завершение анонимного процедурного блока

SELECT * -- Вывод всех строк и столбцов сформированной матрицы
FROM pg_temp.transfer_matrix_2025;