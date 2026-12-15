WITH receipt_totals AS ( -- Расчёт суммарного принятого количества по каждому перемещению
    SELECT  tr.transfer_id,
            COALESCE(SUM(rl.received_quantity), 0)::bigint AS received_quantity
    FROM transfer_receipts tr
    LEFT JOIN receipt_lines rl ON rl.receipt_id = tr.receipt_id
    GROUP BY tr.transfer_id
)

SELECT  t.transfer_number, -- Формирование итоговых столбцов отчёта
        t.sent_at AS transfer_date,
        w.name AS source_warehouse,
        pp.name AS destination_pickup_point,
        r.region_id AS region_code,
        r.name AS region_name,
        p.name AS product_name,
        tl.quantity AS transfer_quantity,
        (DATE '2025-12-31' - (t.sent_at AT TIME ZONE 'UTC')::date + 1) AS days_without_receipt, -- Расчёт дней без приёмки включительно
        o.order_number,
        t.status,
        e.full_name AS responsible_employee

FROM transfers t -- Получение информации о перемещениях и связанных объектах
JOIN transfer_lines tl ON tl.transfer_id = t.transfer_id
JOIN products p ON p.product_id = tl.product_id
JOIN warehouses w ON w.warehouse_id = t.warehouse_id
JOIN pickup_points pp ON pp.pickup_point_id = t.pickup_point_id
JOIN regions r ON r.region_id = pp.region_id
JOIN employees e ON e.employee_id = t.employee_id

LEFT JOIN orders o ON o.order_id = t.order_id -- Подключение заказа с сохранением перемещений без заказа
LEFT JOIN receipt_totals rt ON rt.transfer_id = t.transfer_id -- Подключение приёмок с сохранением перемещений без приёмки

WHERE t.direction = 'на пункт' -- Отбор перемещений со складов на пункты самовывоза
  AND t.status = 'отправлено'
  AND t.sent_at >= TIMESTAMPTZ '2025-01-01 00:00:00+00' -- Ограничение периода отправки календарным 2025 годом
  AND t.sent_at <  TIMESTAMPTZ '2026-01-01 00:00:00+00'
  AND COALESCE(rt.received_quantity, 0) = 0 -- Отбор перемещений без фактически принятого товара
ORDER BY days_without_receipt DESC, t.sent_at ASC; -- Сортировка по убыванию дней ожидания, затем по возрастанию даты отправки