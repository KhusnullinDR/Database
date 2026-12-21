SET search_path TO citylinkory, public;

DROP INDEX IF EXISTS idx_orders_status_created;

ANALYZE orders, order_lines, products, product_categories;

EXPLAIN (ANALYZE, BUFFERS)
SELECT  pc.name AS category,
        SUM(ol.quantity * ol.price) AS total
FROM orders o
JOIN order_lines ol ON ol.order_id = o.order_id
JOIN products p ON p.product_id = ol.product_id
JOIN product_categories pc ON pc.category_id = p.category_id
WHERE o.status = 'закрыт' AND (o.created_at AT TIME ZONE 'UTC')::date
    BETWEEN DATE '2025-09-01' AND DATE '2025-09-07'
GROUP BY pc.name
ORDER BY total DESC;

CREATE INDEX idx_orders_status_created ON orders(status, created_at);

ANALYZE orders, order_lines, products, product_categories;

EXPLAIN (ANALYZE, BUFFERS)
SELECT  pc.name AS category,
        SUM(ol.quantity * ol.price) AS total
FROM orders o
JOIN order_lines ol ON ol.order_id = o.order_id
JOIN products p ON p.product_id = ol.product_id
JOIN product_categories pc ON pc.category_id = p.category_id
WHERE o.status = 'закрыт'
    AND o.created_at >= TIMESTAMPTZ '2025-09-01 00:00:00+00'
    AND o.created_at <  TIMESTAMPTZ '2025-09-08 00:00:00+00'
GROUP BY pc.name
ORDER BY total DESC;