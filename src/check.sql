-- Проверка целостности и покрытия бизнес-сценариев.
\set ON_ERROR_STOP on
SET search_path TO citylinkory, public;

DO $$
DECLARE
    v_count bigint;
BEGIN
    -- 1. Физическая структура.
    SELECT count(*) INTO v_count
    FROM information_schema.tables
    WHERE table_schema = 'citylinkory' AND table_type = 'BASE TABLE';
    IF v_count <> 36 THEN
        RAISE EXCEPTION 'Ожидалось 36 таблиц, найдено %', v_count;
    END IF;

    -- 2. Серийные экземпляры должны соответствовать количеству в партии.
    IF EXISTS (
        SELECT 1
        FROM product_batches b
        JOIN products p USING (product_id)
        JOIN product_categories c USING (category_id)
        WHERE (SELECT count(*) FROM product_items i WHERE i.batch_id = b.batch_id)
              <> CASE WHEN c.is_serialized THEN b.quantity ELSE 0 END
    ) THEN
        RAISE EXCEPTION 'Количество экземпляров не соответствует партиям';
    END IF;

    -- 3. Остаток склада = поступило - отправлено на пункт + принято с пункта - списано.
    IF EXISTS (
        WITH supplied AS (
            SELECT b.product_id, s.warehouse_id, sum(b.quantity)::bigint AS qty
            FROM product_batches b
            JOIN supplies s USING (supply_id)
            WHERE s.status = 'проведена'
            GROUP BY b.product_id, s.warehouse_id
        ), outbound AS (
            SELECT l.product_id, t.warehouse_id, sum(l.quantity)::bigint AS qty
            FROM transfer_lines l
            JOIN transfers t USING (transfer_id)
            WHERE t.sent_at IS NOT NULL AND t.direction = 'на пункт'
            GROUP BY l.product_id, t.warehouse_id
        ), inbound AS (
            SELECT l.product_id, t.warehouse_id, sum(l.received_quantity)::bigint AS qty
            FROM receipt_lines l
            JOIN transfer_receipts r USING (receipt_id)
            JOIN transfers t USING (transfer_id)
            WHERE t.direction = 'на склад'
            GROUP BY l.product_id, t.warehouse_id
        ), scrapped AS (
            SELECT b.product_id, s.warehouse_id, count(*)::bigint AS qty
            FROM product_items i
            JOIN product_batches b USING (batch_id)
            JOIN supplies s USING (supply_id)
            WHERE i.status = 'списан'
            GROUP BY b.product_id, s.warehouse_id
        ), issued_warehouse AS (
            SELECT ol.product_id, o.warehouse_id, sum(il.quantity)::bigint AS qty
            FROM issue_lines il JOIN order_issues oi USING (issue_id)
            JOIN order_lines ol USING (order_line_id)
            JOIN orders o ON o.order_id = ol.order_id AND o.order_id = oi.order_id
            WHERE oi.status = 'проведён' AND o.warehouse_id IS NOT NULL
            GROUP BY ol.product_id, o.warehouse_id
        ), returned_warehouse AS (
            SELECT ol.product_id, o.warehouse_id, sum(rl.quantity)::bigint AS qty
            FROM return_lines rl JOIN returns r USING (return_id)
            JOIN order_lines ol USING (order_line_id)
            JOIN orders o ON o.order_id = ol.order_id AND o.order_id = r.order_id
            WHERE rl.is_usable AND r.status IN ('принят', 'возмещён') AND o.warehouse_id IS NOT NULL
            GROUP BY ol.product_id, o.warehouse_id
        ), expected AS (
            SELECT a.product_id, a.warehouse_id,
                   a.qty - coalesce(o.qty, 0) + coalesce(i.qty, 0) - coalesce(x.qty, 0) - coalesce(iw.qty, 0) + coalesce(rw.qty, 0) AS qty
            FROM supplied a
            LEFT JOIN outbound o USING (product_id, warehouse_id)
            LEFT JOIN inbound i USING (product_id, warehouse_id)
            LEFT JOIN scrapped x USING (product_id, warehouse_id)
            LEFT JOIN issued_warehouse iw USING (product_id, warehouse_id)
            LEFT JOIN returned_warehouse rw USING (product_id, warehouse_id)
        )
        SELECT 1
        FROM warehouse_stock ws
        FULL JOIN expected e USING (product_id, warehouse_id)
        WHERE ws.quantity IS DISTINCT FROM e.qty
    ) THEN
        RAISE EXCEPTION 'Остатки складов не соответствуют поставкам и перемещениям';
    END IF;

    -- 4. Остаток пункта = приёмка со склада - выдача + пригодные принятые возвраты - отправка на склад.
    IF EXISTS (
        WITH received AS (
            SELECT l.product_id, t.pickup_point_id, sum(l.received_quantity)::bigint AS qty
            FROM receipt_lines l
            JOIN transfer_receipts r USING (receipt_id)
            JOIN transfers t USING (transfer_id)
            WHERE t.direction = 'на пункт'
            GROUP BY l.product_id, t.pickup_point_id
        ), issued AS (
            SELECT ol.product_id, o.pickup_point_id, sum(il.quantity)::bigint AS qty
            FROM issue_lines il
            JOIN order_issues oi USING (issue_id)
            JOIN order_lines ol USING (order_line_id)
            JOIN orders o
              ON o.order_id = ol.order_id
             AND o.order_id = oi.order_id
            WHERE oi.status = 'проведён'
            GROUP BY ol.product_id, o.pickup_point_id
        ), usable_returns AS (
            SELECT ol.product_id, o.pickup_point_id, sum(rl.quantity)::bigint AS qty
            FROM return_lines rl
            JOIN returns r USING (return_id)
            JOIN order_lines ol USING (order_line_id)
            JOIN orders o
              ON o.order_id = ol.order_id
             AND o.order_id = r.order_id
            WHERE rl.is_usable AND r.status IN ('принят', 'возмещён')
            GROUP BY ol.product_id, o.pickup_point_id
        ), sent_back AS (
            SELECT l.product_id, t.pickup_point_id, sum(l.received_quantity)::bigint AS qty
            FROM receipt_lines l
            JOIN transfer_receipts r USING (receipt_id)
            JOIN transfers t USING (transfer_id)
            WHERE t.direction = 'на склад'
            GROUP BY l.product_id, t.pickup_point_id
        ), expected AS (
            SELECT ps.product_id, ps.pickup_point_id,
                   coalesce(r.qty, 0) - coalesce(i.qty, 0)
                   + coalesce(u.qty, 0) - coalesce(sb.qty, 0) AS qty
            FROM pickup_point_stock ps
            LEFT JOIN received r ON r.product_id = ps.product_id AND r.pickup_point_id = ps.pickup_point_id
            LEFT JOIN issued i ON i.product_id = ps.product_id AND i.pickup_point_id = ps.pickup_point_id
            LEFT JOIN usable_returns u ON u.product_id = ps.product_id AND u.pickup_point_id = ps.pickup_point_id
            LEFT JOIN sent_back sb ON sb.product_id = ps.product_id AND sb.pickup_point_id = ps.pickup_point_id
        )
        SELECT 1
        FROM pickup_point_stock ps
        JOIN expected e USING (product_id, pickup_point_id)
        WHERE ps.quantity IS DISTINCT FROM e.qty
    ) THEN
        RAISE EXCEPTION 'Остатки пунктов не соответствуют приёмкам, выдачам и возвратам';
    END IF;

    -- 5. Серийные остатки должны совпадать с физическими экземплярами.
    IF EXISTS (
        SELECT 1
        FROM warehouse_stock s
        JOIN products p USING (product_id)
        JOIN product_categories c USING (category_id)
        WHERE c.is_serialized
          AND s.quantity <> (
              SELECT count(*)
              FROM product_items i
              JOIN product_batches b USING (batch_id)
              WHERE b.product_id = s.product_id
                AND i.warehouse_id = s.warehouse_id
                AND i.status IN ('на хранении', 'возвращён')
          )
    ) OR EXISTS (
        SELECT 1
        FROM pickup_point_stock s
        JOIN products p USING (product_id)
        JOIN product_categories c USING (category_id)
        WHERE c.is_serialized
          AND s.quantity <> (
              SELECT count(*)
              FROM product_items i
              JOIN product_batches b USING (batch_id)
              WHERE b.product_id = s.product_id
                AND i.pickup_point_id = s.pickup_point_id
                AND i.status IN ('на хранении', 'возвращён')
          )
    ) THEN
        RAISE EXCEPTION 'Серийные остатки не совпадают с экземплярами';
    END IF;

    -- 6. Принятое количество не может превышать отправленное.
    -- Частичный статус проверяется по всему документу, а не по каждой строке:
    -- одна строка перемещения может быть принята полностью, другая — частично.
    IF EXISTS (
        WITH sent AS (
            SELECT transfer_id, sum(quantity)::bigint AS qty
            FROM transfer_lines GROUP BY transfer_id
        ), received AS (
            SELECT tr.transfer_id, sum(rl.received_quantity)::bigint AS qty
            FROM transfer_receipts tr
            JOIN receipt_lines rl USING (receipt_id)
            GROUP BY tr.transfer_id
        )
        SELECT 1
        FROM transfers t
        JOIN sent s USING (transfer_id)
        LEFT JOIN received r USING (transfer_id)
        WHERE coalesce(r.qty, 0) > s.qty
           OR (t.status = 'принято полностью' AND coalesce(r.qty, 0) <> s.qty)
           OR (t.status = 'принято частично' AND (coalesce(r.qty, 0) <= 0 OR coalesce(r.qty, 0) >= s.qty))
           OR (t.status = 'отправлено' AND coalesce(r.qty, 0) <> 0)
           OR (t.status IN ('создано', 'отменено') AND (t.sent_at IS NOT NULL OR coalesce(r.qty, 0) <> 0))
    ) THEN
        RAISE EXCEPTION 'Нарушено соответствие отправленного и принятого количества';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM transfer_lines tl
        LEFT JOIN LATERAL (
            SELECT coalesce(sum(rl.received_quantity), 0)::bigint AS qty
            FROM transfer_receipts tr
            JOIN receipt_lines rl USING (receipt_id)
            WHERE tr.transfer_id = tl.transfer_id AND rl.product_id = tl.product_id
        ) r ON true
        WHERE r.qty > tl.quantity
    ) THEN
        RAISE EXCEPTION 'По отдельной товарной строке принято больше, чем отправлено';
    END IF;

    -- 7. Принятый серийный экземпляр должен входить в исходное перемещение.
    IF EXISTS (
        SELECT 1
        FROM receipt_items ri
        JOIN transfer_receipts r USING (receipt_id)
        WHERE NOT EXISTS (
            SELECT 1 FROM transfer_items ti
            WHERE ti.transfer_id = r.transfer_id AND ti.item_id = ri.item_id
        )
    ) THEN
        RAISE EXCEPTION 'Принят экземпляр, которого не было в перемещении';
    END IF;

    -- 8. Нельзя выдать больше заказанного или вернуть больше выданного.
    IF EXISTS (
        SELECT 1
        FROM order_lines ol
        CROSS JOIN LATERAL (
            SELECT coalesce(sum(il.quantity), 0) AS qty
            FROM issue_lines il
            JOIN order_issues oi USING (issue_id)
            WHERE il.order_line_id = ol.order_line_id AND oi.status = 'проведён'
        ) issued
        WHERE issued.qty > ol.quantity
    ) THEN
        RAISE EXCEPTION 'Выданное количество превышает количество в заказе';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM order_lines ol
        CROSS JOIN LATERAL (
            SELECT coalesce(sum(il.quantity), 0) AS qty
            FROM issue_lines il
            JOIN order_issues oi USING (issue_id)
            WHERE il.order_line_id = ol.order_line_id AND oi.status = 'проведён'
        ) issued
        CROSS JOIN LATERAL (
            SELECT coalesce(sum(rl.quantity), 0) AS qty
            FROM return_lines rl
            JOIN returns r USING (return_id)
            WHERE rl.order_line_id = ol.order_line_id AND r.status IN ('принят', 'возмещён')
        ) returned
        WHERE returned.qty > issued.qty
    ) THEN
        RAISE EXCEPTION 'Возвращено больше, чем было выдано';
    END IF;

    -- 9. Цена в заказе должна соответствовать региону, дате и скидке договора.
    IF EXISTS (
        SELECT 1
        FROM order_lines ol
        JOIN orders o ON o.order_id = ol.order_id
        LEFT JOIN pickup_points pp USING (pickup_point_id)
        LEFT JOIN warehouses wh ON wh.warehouse_id = o.warehouse_id
        LEFT JOIN corporate_contracts cc USING (contract_id)
        LEFT JOIN prices p
          ON p.product_id = ol.product_id
         AND p.region_id = coalesce(pp.region_id, wh.region_id)
         AND (o.created_at AT TIME ZONE 'UTC')::date >= p.start_date
         AND ((o.created_at AT TIME ZONE 'UTC')::date <= p.end_date OR p.end_date IS NULL)
        WHERE p.price_id IS NULL
           OR ol.price <> round(p.amount * (100 - coalesce(cc.discount_percent, 0)) / 100, 2)
    ) THEN
        RAISE EXCEPTION 'Цена позиции не соответствует региону, дате или скидке';
    END IF;

    -- 10. Гарантия должна ссылаться на фактически выданную позицию и укладываться в срок.
    IF EXISTS (
        SELECT 1
        FROM warranty_claims w
        JOIN order_lines ol USING (order_line_id)
        JOIN products p USING (product_id)
        JOIN product_categories c USING (category_id)
        WHERE NOT EXISTS (
            SELECT 1
            FROM issue_lines il
            JOIN order_issues oi USING (issue_id)
            WHERE il.order_line_id = w.order_line_id
              AND oi.status = 'проведён'
              AND w.claimed_at >= oi.issued_at
              AND w.claimed_at <= oi.issued_at + make_interval(months => c.warranty_months)
        )
        OR (c.is_serialized AND (w.item_id IS NULL OR NOT EXISTS (
            SELECT 1
            FROM issue_items ii
            JOIN order_issues oi USING (issue_id)
            JOIN issue_lines il ON il.issue_id = ii.issue_id
            JOIN order_lines issued_line ON issued_line.order_line_id = il.order_line_id
            JOIN product_items pi ON pi.item_id = ii.item_id
            JOIN product_batches pb ON pb.batch_id = pi.batch_id
            WHERE ii.item_id = w.item_id
              AND issued_line.order_line_id = w.order_line_id
              AND pb.product_id = ol.product_id
              AND oi.order_id = ol.order_id
              AND oi.status = 'проведён'
        )))
        OR (NOT c.is_serialized AND (w.batch_id IS NULL OR NOT EXISTS (
            SELECT 1 FROM product_batches b
            WHERE b.batch_id = w.batch_id AND b.product_id = ol.product_id
        )))
    ) THEN
        RAISE EXCEPTION 'Гарантийное обращение не соответствует выданной позиции или сроку гарантии';
    END IF;

    -- 11. Вместимость мест хранения.
    IF EXISTS (
        SELECT 1 FROM warehouse_stock s
        JOIN warehouses w USING (warehouse_id)
        GROUP BY w.warehouse_id, w.capacity
        HAVING sum(s.quantity) > w.capacity
    ) OR EXISTS (
        SELECT 1 FROM pickup_point_stock s
        JOIN pickup_points p USING (pickup_point_id)
        GROUP BY p.pickup_point_id, p.capacity
        HAVING sum(s.quantity) > p.capacity
    ) THEN
        RAISE EXCEPTION 'Превышена вместимость склада или пункта самовывоза';
    END IF;

    -- 12. Контрольные сценарии должны присутствовать в тестовом наборе.
    IF EXISTS (
        SELECT x.status FROM (VALUES
            ('создан'), ('подтверждён'), ('в пути'), ('готов к выдаче'),
            ('выдан частично'), ('закрыт'), ('отменён')
        ) AS x(status)
        WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.status::text = x.status)
    ) THEN RAISE EXCEPTION 'Не все статусы заказа представлены'; END IF;

    IF EXISTS (
        SELECT x.status FROM (VALUES
            ('создано'), ('отправлено'), ('принято частично'),
            ('принято полностью'), ('отменено')
        ) AS x(status)
        WHERE NOT EXISTS (SELECT 1 FROM transfers t WHERE t.status::text = x.status)
    ) THEN RAISE EXCEPTION 'Не все статусы перемещения представлены'; END IF;

    IF EXISTS (
        SELECT x.status FROM (VALUES ('активен'), ('отгружен'), ('в пункте'), ('исполнен'), ('истёк'), ('отменён')) AS x(status)
        WHERE NOT EXISTS (SELECT 1 FROM reserves r WHERE r.status::text = x.status)
    ) THEN RAISE EXCEPTION 'Не все статусы резерва представлены'; END IF;

    IF EXISTS (
        SELECT x.status FROM (VALUES ('создан'), ('принят'), ('возмещён'), ('отклонён')) AS x(status)
        WHERE NOT EXISTS (SELECT 1 FROM returns r WHERE r.status::text = x.status)
    ) THEN RAISE EXCEPTION 'Не все статусы возврата представлены'; END IF;

    IF EXISTS (
        SELECT x.status FROM (VALUES ('принято'), ('диагностика'), ('ремонт'), ('замена'), ('отказ'), ('закрыто')) AS x(status)
        WHERE NOT EXISTS (SELECT 1 FROM warranty_claims w WHERE w.status::text = x.status)
    ) THEN RAISE EXCEPTION 'Не все статусы гарантийного обращения представлены'; END IF;

    IF EXISTS (
        SELECT x.status FROM (VALUES ('черновик'), ('проведена'), ('отменена')) AS x(status)
        WHERE NOT EXISTS (SELECT 1 FROM supplies s WHERE s.status::text = x.status)
    ) THEN RAISE EXCEPTION 'Не все статусы поставки представлены'; END IF;

    IF EXISTS (
        SELECT x.status FROM (VALUES ('проект'), ('действует'), ('приостановлен'), ('расторгнут'), ('истёк')) AS x(status)
        WHERE NOT EXISTS (SELECT 1 FROM corporate_contracts c WHERE c.status::text = x.status)
    ) THEN RAISE EXCEPTION 'Не все статусы договора представлены'; END IF;

    IF EXISTS (
        SELECT x.status FROM (VALUES ('на хранении'), ('в пути'), ('продан'), ('возвращён'), ('в сервисе'), ('списан')) AS x(status)
        WHERE NOT EXISTS (SELECT 1 FROM product_items i WHERE i.status::text = x.status)
    ) THEN RAISE EXCEPTION 'Не все статусы экземпляра представлены'; END IF;

    IF EXISTS (
        SELECT x.status FROM (VALUES ('активен'), ('приостановлен'), ('прекращён')) AS x(status)
        WHERE NOT EXISTS (SELECT 1 FROM suppliers s WHERE s.status::text = x.status)
    ) THEN RAISE EXCEPTION 'Не все статусы поставщика представлены'; END IF;

    IF EXISTS (
        SELECT x.status FROM (VALUES ('в продаже'), ('выведен из продажи')) AS x(status)
        WHERE NOT EXISTS (SELECT 1 FROM products p WHERE p.status::text = x.status)
    ) THEN RAISE EXCEPTION 'Не все статусы товара представлены'; END IF;

    IF EXISTS (
        SELECT x.status FROM (VALUES ('работает'), ('уволен')) AS x(status)
        WHERE NOT EXISTS (SELECT 1 FROM employees e WHERE e.status::text = x.status)
    ) THEN RAISE EXCEPTION 'Не все статусы сотрудника представлены'; END IF;

    IF EXISTS (
        SELECT x.status FROM (VALUES ('активен'), ('неактивен')) AS x(status)
        WHERE NOT EXISTS (
            SELECT 1 FROM corporate_clients c WHERE c.status::text = x.status
            UNION ALL
            SELECT 1 FROM private_clients p WHERE p.status::text = x.status
        )
    ) THEN RAISE EXCEPTION 'Не все статусы активности представлены'; END IF;

    IF NOT EXISTS (SELECT 1 FROM transfers WHERE direction = 'на склад')
       OR NOT EXISTS (SELECT 1 FROM transfers WHERE direction = 'на пункт') THEN
        RAISE EXCEPTION 'Не представлены оба направления перемещения';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM order_lines ol
        JOIN reserves r USING (order_line_id)
        GROUP BY ol.order_line_id, ol.quantity
        HAVING sum(r.quantity) > ol.quantity
    ) THEN
        RAISE EXCEPTION 'Зарезервированное количество превышает количество позиции заказа';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM order_issues WHERE status = 'аннулирован')
       OR NOT EXISTS (SELECT 1 FROM order_issues WHERE status = 'проведён')
       OR NOT EXISTS (SELECT 1 FROM payments WHERE status = 'аннулирован')
       OR NOT EXISTS (SELECT 1 FROM payments WHERE status = 'проведён') THEN
        RAISE EXCEPTION 'Не представлены оба статуса проведения';
    END IF;

    IF NOT EXISTS (
        SELECT order_line_id FROM reserves
        GROUP BY order_line_id HAVING count(DISTINCT warehouse_id) > 1
    ) THEN
        RAISE EXCEPTION 'Нет примера резервирования одной позиции на нескольких складах';
    END IF;

    -- 13. История статусов и валюта кредитных лимитов.
    -- В начальном наборе ЛР6 не должно быть превышений задолженности.
    -- Черновики, включая контрольные заказы, не занимают лимит.
    IF EXISTS (
        SELECT 1 FROM orders o
        LEFT JOIN LATERAL (SELECT h.status FROM order_status_history h
            WHERE h.order_id = o.order_id ORDER BY h.changed_at DESC LIMIT 1) last_status ON true
        WHERE last_status.status IS DISTINCT FROM o.status OR NOT EXISTS (
            SELECT 1 FROM order_status_history h WHERE h.order_id = o.order_id
            AND h.changed_at = o.created_at AND h.status = 'создан')
        OR EXISTS (SELECT 1 FROM order_status_history h WHERE h.order_id = o.order_id AND h.changed_at < o.created_at)
    ) THEN RAISE EXCEPTION 'История статусов не соответствует заказам'; END IF;
    IF EXISTS (
        SELECT 1 FROM credit_limits cl WHERE cl.currency <> 'RUB'
    ) THEN RAISE EXCEPTION 'Валюта кредитного лимита не RUB'; END IF;
    IF EXISTS (
        WITH order_totals AS (
            SELECT order_id, SUM(quantity * price) AS amount
            FROM order_lines GROUP BY order_id
        ), payment_totals AS (
            SELECT order_id, SUM(amount) AS paid
            FROM payments WHERE status = 'проведён' GROUP BY order_id
        ), debts AS (
            SELECT o.order_id, o.contract_id, cc.corporate_client_id,
                   (o.created_at AT TIME ZONE 'UTC')::date AS order_date,
                   GREATEST(0, COALESCE(ot.amount, 0) - COALESCE(pt.paid, 0)) AS unpaid
            FROM orders o
            JOIN corporate_contracts cc ON cc.contract_id = o.contract_id
            LEFT JOIN order_totals ot ON ot.order_id = o.order_id
            LEFT JOIN payment_totals pt ON pt.order_id = o.order_id
            WHERE o.status IN ('подтверждён', 'в пути', 'готов к выдаче',
                               'выдан частично', 'закрыт')
        ), client_totals AS (
            SELECT corporate_client_id, SUM(unpaid) AS occupied
            FROM debts GROUP BY corporate_client_id
        )
        SELECT 1 FROM debts d
        JOIN client_totals ct ON ct.corporate_client_id = d.corporate_client_id
        LEFT JOIN credit_limits cl ON cl.contract_id = d.contract_id
            AND cl.start_date <= d.order_date
            AND (cl.end_date IS NULL OR cl.end_date >= d.order_date)
        WHERE d.unpaid > 0 AND (cl.limit_id IS NULL OR ct.occupied > cl.amount)
    ) THEN
        RAISE EXCEPTION 'Превышение кредитного лимита или отсутствует лимит на дату заказа';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM orders WHERE warehouse_id IS NOT NULL)
       OR NOT EXISTS (SELECT 1 FROM orders WHERE pickup_point_id IS NOT NULL) THEN
        RAISE EXCEPTION 'Не представлены оба способа выдачи'; END IF;
    -- 14. Новые связи ЛР6: количество выдачи распределено по конкретным резервам.
    IF EXISTS (
        SELECT 1 FROM issue_lines il
        WHERE il.quantity <> COALESCE((
            SELECT SUM(a.quantity) FROM reserve_issue_allocations a
            WHERE a.issue_id = il.issue_id AND a.order_line_id = il.order_line_id
        ), 0)
    ) OR EXISTS (
        SELECT 1 FROM reserve_balances WHERE remaining_quantity < 0
    ) THEN
        RAISE EXCEPTION 'Распределение выдачи по резервам некорректно';
    END IF;
    IF EXISTS (
        SELECT 1 FROM warehouse_available_stock WHERE available_quantity < 0
    ) OR EXISTS (
        SELECT 1 FROM reserve_balances r
        LEFT JOIN warehouse_stock s ON s.product_id = r.product_id AND s.warehouse_id = r.warehouse_id
        WHERE r.status = 'активен' AND r.remaining_quantity > 0 AND s.product_id IS NULL
    ) THEN
        RAISE EXCEPTION 'Активные резервы превышают физический остаток';
    END IF;

    -- 15. Серийные экземпляры должны соответствовать товару в документе выдачи/возврата.
    -- Позицию заказа определяем по паре заказ + товар (UNIQUE в order_lines).
    IF EXISTS (
        SELECT 1 FROM issue_items ii
        JOIN order_issues oi ON oi.issue_id = ii.issue_id
        JOIN product_items pi ON pi.item_id = ii.item_id
        JOIN product_batches pb ON pb.batch_id = pi.batch_id
        JOIN products p ON p.product_id = pb.product_id
        JOIN product_categories c ON c.category_id = p.category_id
        WHERE NOT c.is_serialized OR NOT EXISTS (
            SELECT 1 FROM issue_lines il
            JOIN order_lines ol ON ol.order_line_id = il.order_line_id
            WHERE il.issue_id = ii.issue_id
              AND ol.order_id = oi.order_id
              AND ol.product_id = pb.product_id
        )
    ) OR EXISTS (
        SELECT 1 FROM issue_lines il
        JOIN order_issues oi ON oi.issue_id = il.issue_id
        JOIN order_lines ol ON ol.order_line_id = il.order_line_id
        JOIN products p ON p.product_id = ol.product_id
        JOIN product_categories c ON c.category_id = p.category_id
        WHERE oi.order_id <> ol.order_id
           OR (SELECT COUNT(*) FROM issue_items ii
               JOIN product_items pi ON pi.item_id = ii.item_id
               JOIN product_batches pb ON pb.batch_id = pi.batch_id
               WHERE ii.issue_id = il.issue_id AND pb.product_id = ol.product_id)
              <> CASE WHEN c.is_serialized THEN il.quantity ELSE 0 END
    ) THEN
        RAISE EXCEPTION 'Серийные экземпляры не соответствуют позициям выдачи';
    END IF;
    IF EXISTS (
        SELECT 1 FROM return_lines rl
        JOIN returns r ON r.return_id = rl.return_id
        JOIN order_lines ol ON ol.order_line_id = rl.order_line_id
        JOIN products p ON p.product_id = ol.product_id
        JOIN product_categories c ON c.category_id = p.category_id
        WHERE r.order_id <> ol.order_id
           OR (SELECT COUNT(*) FROM return_items ri
               JOIN product_items pi ON pi.item_id = ri.item_id
               JOIN product_batches pb ON pb.batch_id = pi.batch_id
               WHERE ri.return_id = rl.return_id AND pb.product_id = ol.product_id)
              <> CASE WHEN c.is_serialized THEN rl.quantity ELSE 0 END
    ) OR EXISTS (
        SELECT 1 FROM return_items ri
        JOIN returns r ON r.return_id = ri.return_id
        JOIN order_issues oi ON oi.issue_id = ri.issue_id
        JOIN product_items pi ON pi.item_id = ri.item_id
        JOIN product_batches pb ON pb.batch_id = pi.batch_id
        WHERE oi.order_id <> r.order_id OR oi.status <> 'проведён' OR oi.issued_at > r.returned_at
           OR NOT EXISTS (
                SELECT 1 FROM order_lines ol
                JOIN return_lines rl ON rl.order_line_id = ol.order_line_id
                WHERE rl.return_id = ri.return_id
                  AND ol.order_id = r.order_id
                  AND ol.product_id = pb.product_id
           )
    ) OR EXISTS (
        SELECT ri.issue_id, ri.item_id FROM return_items ri
        JOIN returns r ON r.return_id = ri.return_id
        WHERE r.status <> 'отклонён'
        GROUP BY ri.issue_id, ri.item_id HAVING COUNT(*) > 1
    ) THEN
        RAISE EXCEPTION 'Серийные экземпляры в возврате не соответствуют выдаче';
    END IF;
    -- Созданные заявки тоже занимают доступный для возврата остаток;
    -- отклонённые заявки не занимают его. Проверка не меняет физический остаток.
    IF EXISTS (
        SELECT 1 FROM return_lines rl
        JOIN returns r ON r.return_id = rl.return_id
        WHERE rl.quantity > COALESCE((
            SELECT SUM(il.quantity) FROM issue_lines il
            JOIN order_issues oi ON oi.issue_id = il.issue_id
            WHERE il.order_line_id = rl.order_line_id AND oi.status = 'проведён'
              AND oi.order_id = r.order_id AND oi.issued_at <= r.returned_at
        ), 0)
    ) OR EXISTS (
        SELECT 1 FROM order_lines ol
        WHERE COALESCE((SELECT SUM(rl.quantity) FROM return_lines rl
            JOIN returns r ON r.return_id = rl.return_id
            WHERE rl.order_line_id = ol.order_line_id AND r.status <> 'отклонён'), 0)
            > COALESCE((SELECT SUM(il.quantity) FROM issue_lines il
            JOIN order_issues oi ON oi.issue_id = il.issue_id
            WHERE il.order_line_id = ol.order_line_id AND oi.status = 'проведён'), 0)
    ) THEN
        RAISE EXCEPTION 'Возврат превышает доступное для возврата количество';
    END IF;

    RAISE NOTICE 'Все проверки целостности и контрольные сценарии пройдены.';
END $$;

-- Краткий отчёт по объёму и статусам.
SELECT count(*) AS tables_count
FROM information_schema.tables
WHERE table_schema = 'citylinkory' AND table_type = 'BASE TABLE';

SELECT status, count(*) AS orders_count
FROM orders GROUP BY status ORDER BY status;

SELECT direction, status, count(*) AS transfers_count
FROM transfers GROUP BY direction, status ORDER BY direction, status;

SELECT table_name, row_count
FROM (
    SELECT 'product_categories' AS table_name, count(*) AS row_count FROM product_categories
    UNION ALL SELECT 'suppliers', count(*) FROM suppliers
    UNION ALL SELECT 'regions', count(*) FROM regions
    UNION ALL SELECT 'corporate_clients', count(*) FROM corporate_clients
    UNION ALL SELECT 'private_clients', count(*) FROM private_clients
    UNION ALL SELECT 'employees', count(*) FROM employees
    UNION ALL SELECT 'products', count(*) FROM products
    UNION ALL SELECT 'warehouses', count(*) FROM warehouses
    UNION ALL SELECT 'pickup_points', count(*) FROM pickup_points
    UNION ALL SELECT 'prices', count(*) FROM prices
    UNION ALL SELECT 'corporate_contracts', count(*) FROM corporate_contracts
    UNION ALL SELECT 'credit_limits', count(*) FROM credit_limits
    UNION ALL SELECT 'supplies', count(*) FROM supplies
    UNION ALL SELECT 'product_batches', count(*) FROM product_batches
    UNION ALL SELECT 'product_items', count(*) FROM product_items
    UNION ALL SELECT 'orders', count(*) FROM orders
    UNION ALL SELECT 'order_status_history', count(*) FROM order_status_history
    UNION ALL SELECT 'order_lines', count(*) FROM order_lines
    UNION ALL SELECT 'reserves', count(*) FROM reserves
    UNION ALL SELECT 'transfers', count(*) FROM transfers
    UNION ALL SELECT 'transfer_receipts', count(*) FROM transfer_receipts
    UNION ALL SELECT 'returns', count(*) FROM returns
    UNION ALL SELECT 'warranty_claims', count(*) FROM warranty_claims
    UNION ALL SELECT 'order_issues', count(*) FROM order_issues
    UNION ALL SELECT 'payments', count(*) FROM payments
    UNION ALL SELECT 'warehouse_stock', count(*) FROM warehouse_stock
    UNION ALL SELECT 'pickup_point_stock', count(*) FROM pickup_point_stock
    UNION ALL SELECT 'transfer_lines', count(*) FROM transfer_lines
    UNION ALL SELECT 'transfer_items', count(*) FROM transfer_items
    UNION ALL SELECT 'receipt_lines', count(*) FROM receipt_lines
    UNION ALL SELECT 'receipt_items', count(*) FROM receipt_items
    UNION ALL SELECT 'issue_lines', count(*) FROM issue_lines
    UNION ALL SELECT 'issue_items', count(*) FROM issue_items
    UNION ALL SELECT 'return_lines', count(*) FROM return_lines
    UNION ALL SELECT 'return_items', count(*) FROM return_items
    UNION ALL SELECT 'reserve_issue_allocations', count(*) FROM reserve_issue_allocations
) AS counts
ORDER BY table_name;
