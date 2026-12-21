SET search_path TO citylinkory, public;

DROP INDEX IF EXISTS idx_transfer_lines_product;

ANALYZE transfer_lines, transfers, warehouses, pickup_points;

EXPLAIN (ANALYZE, BUFFERS)
SELECT  w.name AS warehouse,
        pp.name AS pickup_point,
        SUM(tl.quantity) AS quantity
FROM transfer_lines tl
JOIN transfers t ON t.transfer_id = tl.transfer_id
JOIN warehouses w ON w.warehouse_id = t.warehouse_id
JOIN pickup_points pp ON pp.pickup_point_id = t.pickup_point_id
WHERE tl.product_id = 17 AND t.direction = 'на пункт'
    AND t.sent_at IS NOT NULL AND t.status <> 'отменено'
GROUP BY w.name, pp.name
ORDER BY quantity DESC;

CREATE INDEX idx_transfer_lines_product ON transfer_lines(product_id, transfer_id) INCLUDE (quantity);

ANALYZE transfer_lines, transfers, warehouses, pickup_points;

EXPLAIN (ANALYZE, BUFFERS)
SELECT  w.name AS warehouse,
        pp.name AS pickup_point,
        SUM(tl.quantity) AS quantity
FROM transfer_lines tl
JOIN transfers t ON t.transfer_id = tl.transfer_id
JOIN warehouses w ON w.warehouse_id = t.warehouse_id
JOIN pickup_points pp ON pp.pickup_point_id = t.pickup_point_id
WHERE tl.product_id = 17 AND t.direction = 'на пункт'
    AND t.sent_at IS NOT NULL AND t.status <> 'отменено'
GROUP BY w.name, pp.name
ORDER BY quantity DESC;