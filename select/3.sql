WITH params AS ( -- Определение отчётной даты и верхней границы периода
    SELECT  DATE '2025-12-31' AS report_date,
            TIMESTAMPTZ '2026-01-01 00:00:00+00' AS next_day
),

active_contracts AS ( -- Получение действующих договоров и их кредитных лимитов на отчётную дату
    SELECT  cc.contract_id,
            cc.contract_number,
            cc.corporate_client_id,
            cc.payment_delay_days,
            cc.start_date AS contract_start,
            cl.amount AS credit_limit,
            cl.currency
    FROM corporate_contracts cc
    JOIN credit_limits cl ON cl.contract_id = cc.contract_id
    CROSS JOIN params p
    WHERE cc.status = 'действует' -- Проверка статуса и периода действия договора
      AND cc.start_date <= p.report_date
      AND (cc.end_date IS NULL OR cc.end_date >= p.report_date)
      AND cl.start_date <= p.report_date -- Проверка периода действия кредитного лимита
      AND (cl.end_date IS NULL OR cl.end_date >= p.report_date)
),

orders_as_of AS ( -- Получение заказов с учётом их статуса на отчётную дату
    SELECT  o.order_id,
            o.contract_id,
            o.created_at,
            o.payment_due_date,
            ac.payment_delay_days
    FROM orders o
    JOIN active_contracts ac ON ac.contract_id = o.contract_id
    CROSS JOIN params p
    JOIN LATERAL ( -- Поиск последнего статуса каждого заказа до окончания 2025 года
        SELECT osh.status
        FROM order_status_history osh
        WHERE osh.order_id = o.order_id
          AND osh.changed_at < p.next_day
        ORDER BY osh.changed_at DESC
        LIMIT 1
    ) sh ON TRUE
    WHERE o.created_at < p.next_day -- Отбор заказов, оформленных до отчётной даты включительно
      AND (o.created_at AT TIME ZONE 'UTC')::date >= ac.contract_start
      AND sh.status IN ( -- Отбор подтверждённых и последующих стадий выполнения заказа
          'подтверждён',
          'в пути',
          'готов к выдаче',
          'выдан частично',
          'закрыт'
      )
),

order_totals AS ( -- Расчёт полной стоимости и срока оплаты каждого заказа
    SELECT  o.order_id,
            o.contract_id,
            o.created_at,
            COALESCE( -- Определение срока оплаты с учётом договорной отсрочки при отсутствии указанной даты
                o.payment_due_date,
                (o.created_at AT TIME ZONE 'UTC')::date
                + o.payment_delay_days
            ) AS due_date,
            SUM(ol.price * ol.quantity) AS order_amount
    FROM orders_as_of o
    JOIN order_lines ol ON ol.order_id = o.order_id
    GROUP BY o.order_id,
             o.contract_id,
             o.created_at,
             o.payment_due_date,
             o.payment_delay_days
),

payment_totals AS ( -- Расчёт суммы проведённых оплат по каждому заказу
    SELECT  pay.order_id,
            SUM(pay.amount) AS paid_amount
    FROM payments pay
    CROSS JOIN params p
    WHERE pay.status = 'проведён'
      AND pay.paid_at < p.next_day
    GROUP BY pay.order_id
),

unpaid_orders AS ( -- Расчёт неоплаченного остатка по каждому заказу
    SELECT  ot.order_id,
            ot.contract_id,
            ot.created_at,
            ot.due_date,
            ot.order_amount,
            COALESCE(pt.paid_amount, 0) AS paid_amount,
            ot.order_amount - COALESCE(pt.paid_amount, 0)
                AS unpaid_amount
    FROM order_totals ot
    LEFT JOIN payment_totals pt ON pt.order_id = ot.order_id
    WHERE ot.order_amount - COALESCE(pt.paid_amount, 0) > 0 -- Исключение полностью оплаченных заказов
),

client_excess AS ( -- Расчёт задолженности и превышения кредитного лимита по каждому договору
    SELECT  c.corporate_client_id,
            c.name AS client_name,
            ac.contract_id,
            ac.contract_number,
            ac.credit_limit,
            ac.currency,
            SUM(uo.unpaid_amount) AS occupied_limit,
            SUM(uo.unpaid_amount) - ac.credit_limit AS excess_amount,
            COUNT(DISTINCT uo.order_id) AS unpaid_orders_count,
            MIN((uo.created_at AT TIME ZONE 'UTC')::date)
                AS oldest_order_date,
            MAX((uo.created_at AT TIME ZONE 'UTC')::date)
                AS newest_order_date,
            MAX( -- Определение максимального количества дней просрочки оплаты
                GREATEST(0, p.report_date - uo.due_date)
            ) AS max_overdue_days
    FROM active_contracts ac
    JOIN corporate_clients c
        ON c.corporate_client_id = ac.corporate_client_id
    JOIN unpaid_orders uo ON uo.contract_id = ac.contract_id
    CROSS JOIN params p
    GROUP BY c.corporate_client_id,
             c.name,
             ac.contract_id,
             ac.contract_number,
             ac.credit_limit,
             ac.currency
    HAVING SUM(uo.unpaid_amount) > ac.credit_limit -- Отбор только договоров с превышенным лимитом
),

average_excess AS ( -- Расчёт среднего превышения среди всех нарушителей
    SELECT AVG(excess_amount) AS avg_excess
    FROM client_excess
)

SELECT  ce.corporate_client_id, -- Формирование итоговых столбцов отчёта
        ce.client_name,
        ce.contract_number,
        ROUND(ce.credit_limit, 2) AS credit_limit,
        ce.currency,
        ROUND(ce.occupied_limit, 2) AS occupied_limit,
        ROUND(ce.excess_amount, 2) AS excess_amount,
        ROUND(ae.avg_excess, 2) AS average_excess,
        ROUND( -- Расчёт отношения превышения клиента к среднему превышению в процентах
            100.0 * ce.excess_amount / NULLIF(ae.avg_excess, 0),
            2
        ) AS excess_percent,
        ce.unpaid_orders_count,
        ce.oldest_order_date,
        ce.newest_order_date,
        ce.max_overdue_days
FROM client_excess ce -- Получение данных о клиентах с превышенным лимитом
CROSS JOIN average_excess ae -- Добавление среднего превышения к каждой строке
WHERE ce.excess_amount >= ae.avg_excess * 1.5 -- Отбор по превышению не менее 150% от среднего
   OR ce.excess_amount >= 100000 -- Или по абсолютному превышению не менее 100 000 рублей
ORDER BY ce.excess_amount DESC; -- Сортировка по убыванию суммы превышения