WITH issued_lines_2025 AS ( -- Получение фактически выданных позиций за 2025 год
    SELECT  oi.order_id,
            il.order_line_id,
            SUM(il.quantity)::bigint AS issued_quantity
    FROM order_issues oi
    JOIN issue_lines il ON il.issue_id = oi.issue_id
    JOIN order_lines ol ON ol.order_line_id = il.order_line_id
    JOIN orders o ON o.order_id = oi.order_id AND o.order_id = ol.order_id
    WHERE oi.status = 'проведён'
      AND oi.issued_at >= TIMESTAMPTZ '2025-01-01 00:00:00+00'
      AND oi.issued_at <  TIMESTAMPTZ '2026-01-01 00:00:00+00'
    GROUP BY oi.order_id, il.order_line_id
),

sold_lines AS ( -- Определение региона продажи и стоимости выданного товара
    SELECT  i.order_id,
            i.order_line_id,
            o.contract_id,
            COALESCE(pp.region_id, w.region_id) AS region_id,
            i.issued_quantity,
            (ol.price * i.issued_quantity)::numeric(14,2) AS gross_amount
    FROM issued_lines_2025 i
    JOIN order_lines ol ON ol.order_line_id = i.order_line_id
    JOIN orders o ON o.order_id = i.order_id
    LEFT JOIN pickup_points pp ON pp.pickup_point_id = o.pickup_point_id
    LEFT JOIN warehouses w ON w.warehouse_id = o.warehouse_id
),

returns_by_line AS ( -- Расчёт суммы возвратов по каждой позиции заказа за 2025 год
    SELECT  rl.order_line_id,
            SUM(rl.amount)::numeric(14,2) AS return_amount
    FROM returns r
    JOIN return_lines rl ON rl.return_id = r.return_id
    JOIN order_lines ol ON ol.order_line_id = rl.order_line_id AND ol.order_id = r.order_id
    WHERE r.status IN ('принят', 'возмещён')
      AND r.returned_at >= TIMESTAMPTZ '2025-01-01 00:00:00+00'
      AND r.returned_at <  TIMESTAMPTZ '2026-01-01 00:00:00+00'
    GROUP BY rl.order_line_id
),

region_sales AS ( -- Расчёт основных показателей продаж по каждому региону
    SELECT  sl.region_id,
            COUNT(DISTINCT sl.order_id) AS issued_orders,
            COUNT(DISTINCT sl.order_id) FILTER (WHERE sl.contract_id IS NOT NULL) AS corporate_orders,
            COUNT(DISTINCT sl.order_line_id) AS issued_positions,
            SUM(sl.issued_quantity)::bigint AS issued_quantity,
            SUM(sl.gross_amount) AS gross_revenue,
            SUM(COALESCE(rb.return_amount, 0)) AS return_amount,
            SUM(sl.gross_amount - COALESCE(rb.return_amount, 0)) AS net_revenue,
            COALESCE(
                SUM(sl.gross_amount - COALESCE(rb.return_amount, 0)) FILTER (WHERE sl.contract_id IS NOT NULL),
                0
            ) AS corporate_net_revenue
    FROM sold_lines sl
    LEFT JOIN returns_by_line rb ON rb.order_line_id = sl.order_line_id
    GROUP BY sl.region_id
),

warranty_by_region AS ( -- Подсчёт гарантийных обращений по проданным позициям в каждом регионе
    SELECT  sl.region_id,
            COUNT(DISTINCT wc.claim_id) AS warranty_claims
    FROM sold_lines sl
    JOIN warranty_claims wc ON wc.order_line_id = sl.order_line_id
    WHERE wc.claimed_at >= TIMESTAMPTZ '2025-01-01 00:00:00+00'
      AND wc.claimed_at <  TIMESTAMPTZ '2026-01-01 00:00:00+00'
    GROUP BY sl.region_id
),

region_points AS ( -- Подсчёт количества пунктов самовывоза в каждом регионе
    SELECT  pp.region_id,
            COUNT(*) AS points_count
    FROM pickup_points pp
    GROUP BY pp.region_id
),

region_warehouses AS ( -- Подсчёт количества складов в каждом регионе
    SELECT  w.region_id,
            COUNT(*) AS warehouses_count
    FROM warehouses w
    GROUP BY w.region_id
)

SELECT  r.region_id AS region_code, -- Формирование итоговых столбцов отчёта
        r.name AS region_name,
        rs.issued_orders,
        rs.corporate_orders,
        rs.issued_positions,
        rs.issued_quantity,
        ROUND(rs.gross_revenue, 2) AS gross_revenue,
        ROUND(rs.return_amount, 2) AS return_amount,
        ROUND(rs.net_revenue, 2) AS net_revenue,
        ROUND(100.0 * rs.corporate_net_revenue / NULLIF(rs.net_revenue, 0), 2) AS corporate_revenue_share_percent,
        COALESCE(rp.points_count, 0) AS pickup_points_count,
        COALESCE(rw.warehouses_count, 0) AS warehouses_count,
        COALESCE(wr.warranty_claims, 0) AS warranty_claims
FROM region_sales rs -- Объединение рассчитанных показателей по идентификатору региона
JOIN regions r ON r.region_id = rs.region_id
LEFT JOIN warranty_by_region wr ON wr.region_id = rs.region_id
LEFT JOIN region_points rp ON rp.region_id = rs.region_id
LEFT JOIN region_warehouses rw ON rw.region_id = rs.region_id
WHERE rs.issued_orders >= 8 AND rs.net_revenue >= 300000 -- Отбор регионов по условиям задания
ORDER BY rs.net_revenue DESC; -- Сортировка по убыванию выручки после возвратов