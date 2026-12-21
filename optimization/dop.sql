SET search_path TO citylinkory, public;

DROP INDEX IF EXISTS idx_orders_status_created;
ANALYZE orders;

EXPLAIN (ANALYZE, BUFFERS)
SELECT *
FROM orders
WHERE status IS NOT NULL;

CREATE INDEX idx_orders_status_created
    ON orders(status, created_at);

ANALYZE orders;

EXPLAIN (ANALYZE, BUFFERS)
SELECT *
FROM orders
WHERE status IS NOT NULL;