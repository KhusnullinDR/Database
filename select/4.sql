WITH months AS ( -- Формирование календаря из 12 месяцев для вывода месяцев без продаж
    SELECT  generate_series(
                DATE '2025-01-01',
                DATE '2025-12-01',
                INTERVAL '1 month'
            )::date AS month_start
),

issued_order_lines AS ( -- Получение фактически выданных позиций заказов за 2025 год
    SELECT  oi.order_id,
            date_trunc('month', o.created_at AT TIME ZONE 'UTC')::date AS month_start,
            o.pickup_point_id,
            ol.order_line_id,
            ol.price,
            SUM(il.quantity)::bigint AS issued_quantity
    FROM order_issues oi
    JOIN issue_lines il ON il.issue_id = oi.issue_id
    JOIN order_lines ol ON ol.order_line_id = il.order_line_id
    JOIN orders o ON o.order_id = oi.order_id AND o.order_id = ol.order_id
    WHERE oi.status = 'проведён' -- Отбор только проведённых документов выдачи
      AND oi.issued_at >= TIMESTAMPTZ '2025-01-01 00:00:00+00'
      AND oi.issued_at <  TIMESTAMPTZ '2026-01-01 00:00:00+00'
      AND o.created_at >= TIMESTAMPTZ '2025-01-01 00:00:00+00' -- Отбор заказов, оформленных в 2025 году
      AND o.created_at <  TIMESTAMPTZ '2026-01-01 00:00:00+00'
    GROUP BY oi.order_id, -- Объединение частичных выдач одной позиции заказа
             date_trunc('month', o.created_at AT TIME ZONE 'UTC')::date,
             o.pickup_point_id,
             ol.order_line_id,
             ol.price
),

issued_orders AS ( -- Формирование списка уникальных заказов, по которым была выдача
    SELECT DISTINCT order_id
    FROM issued_order_lines
),

monthly_sales AS ( -- Расчёт основных показателей продаж по месяцам оформления заказов
    SELECT  month_start,
            COUNT(DISTINCT order_id) AS issued_orders,
            COUNT(DISTINCT order_line_id) AS issued_positions,
            SUM(issued_quantity)::bigint AS issued_quantity,
            SUM(price * issued_quantity) AS gross_revenue,
            COUNT(DISTINCT order_id) FILTER (WHERE pickup_point_id IS NOT NULL) AS pickup_orders
    FROM issued_order_lines
    GROUP BY month_start
),

monthly_returns AS ( -- Расчёт суммы возвратов по выданным позициям за каждый месяц
    SELECT  i.month_start,
            SUM(rl.amount) AS return_amount
    FROM issued_order_lines i
    JOIN returns r ON r.order_id = i.order_id
    JOIN return_lines rl ON rl.return_id = r.return_id AND rl.order_line_id = i.order_line_id
    WHERE r.status IN ('принят', 'возмещён') -- Отбор фактически принятых или возмещённых возвратов
      AND r.returned_at >= TIMESTAMPTZ '2025-01-01 00:00:00+00'
      AND r.returned_at <  TIMESTAMPTZ '2026-01-01 00:00:00+00'
      AND date_trunc('month', r.returned_at AT TIME ZONE 'UTC')::date = i.month_start -- Проверка совпадения месяца возврата и оформления заказа
    GROUP BY i.month_start
),

expired_reserves AS ( -- Подсчёт заказов с истёкшими резервами по месяцам истечения
    SELECT  date_trunc('month', rs.expires_at AT TIME ZONE 'UTC')::date AS month_start,
            COUNT(DISTINCT ol.order_id) AS expired_orders
    FROM reserves rs
    JOIN order_lines ol ON ol.order_line_id = rs.order_line_id
    WHERE rs.status = 'истёк' -- Отбор истёкших резервов за 2025 год
      AND rs.expires_at >= TIMESTAMPTZ '2025-01-01 00:00:00+00'
      AND rs.expires_at <  TIMESTAMPTZ '2026-01-01 00:00:00+00'
      AND EXISTS ( -- Проверка наличия хотя бы одной выдачи по заказу
          SELECT 1
          FROM issued_orders io
          WHERE io.order_id = ol.order_id
      )
    GROUP BY date_trunc('month', rs.expires_at AT TIME ZONE 'UTC')::date
),

monthly_base AS ( -- Объединение месячных показателей и замена отсутствующих значений нулями
    SELECT  m.month_start,
            EXTRACT(MONTH FROM m.month_start)::integer AS month_number,
            COALESCE(s.issued_orders, 0) AS issued_orders,
            COALESCE(s.issued_positions, 0) AS issued_positions,
            COALESCE(s.issued_quantity, 0) AS issued_quantity,
            COALESCE(s.gross_revenue, 0) - COALESCE(r.return_amount, 0) AS net_revenue,
            COALESCE(s.pickup_orders, 0) AS pickup_orders,
            COALESCE(e.expired_orders, 0) AS expired_reserve_orders
    FROM months m -- Использование календаря в качестве основы для сохранения всех 12 месяцев
    LEFT JOIN monthly_sales s ON s.month_start = m.month_start
    LEFT JOIN monthly_returns r ON r.month_start = m.month_start
    LEFT JOIN expired_reserves e ON e.month_start = m.month_start
),

monthly_with_previous AS ( -- Получение выручки предыдущего месяца
    SELECT  *,
            LAG(net_revenue) OVER (ORDER BY month_start) AS previous_revenue
    FROM monthly_base
)

SELECT  CASE month_number -- Преобразование номера месяца в его текстовое название
            WHEN 1 THEN 'Январь'
            WHEN 2 THEN 'Февраль'
            WHEN 3 THEN 'Март'
            WHEN 4 THEN 'Апрель'
            WHEN 5 THEN 'Май'
            WHEN 6 THEN 'Июнь'
            WHEN 7 THEN 'Июль'
            WHEN 8 THEN 'Август'
            WHEN 9 THEN 'Сентябрь'
            WHEN 10 THEN 'Октябрь'
            WHEN 11 THEN 'Ноябрь'
            ELSE 'Декабрь'
        END AS month_name,

        month_number, -- Вывод основных месячных показателей
        issued_orders,
        issued_positions,
        issued_quantity,
        ROUND(net_revenue, 2) AS net_revenue,
        pickup_orders,
        expired_reserve_orders,

        CASE -- Расчёт процентного изменения выручки относительно предыдущего месяца
            WHEN month_number = 1 THEN '-'
            WHEN previous_revenue = 0 THEN '-'
            ELSE TO_CHAR( -- Форматирование рассчитанного процента в текстовую строку
                ROUND(
                    (net_revenue - previous_revenue)
                    / NULLIF(previous_revenue, 0) * 100,
                    2
                ),
                'FM999999990.00'
            ) || '%'
        END AS revenue_change_percent,

        ROUND( -- Расчёт нарастающего итога выручки с начала года до текущего месяца
            SUM(net_revenue) OVER (
                ORDER BY month_start
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
            ),
            2
        ) AS cumulative_revenue,

        ROUND( -- Расчёт скользящего среднего за текущий и два предыдущих месяца
            AVG(net_revenue) OVER (
                ORDER BY month_start
                ROWS BETWEEN 2 PRECEDING AND CURRENT ROW
            ),
            2
        ) AS average_revenue_3_months

FROM monthly_with_previous -- Получение подготовленных месячных показателей
ORDER BY month_number; -- Сортировка месяцев в календарном порядке