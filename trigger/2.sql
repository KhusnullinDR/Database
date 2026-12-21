SET search_path TO citylinkory, public;

CREATE OR REPLACE FUNCTION check_return_lines_statement()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = citylinkory, public
AS $$
BEGIN
    PERFORM ol.order_line_id
    FROM order_lines ol
    JOIN (
        SELECT DISTINCT n.order_line_id
        FROM new_return_lines n
    ) n ON n.order_line_id = ol.order_line_id
    ORDER BY ol.order_line_id
    FOR UPDATE OF ol; -- блокируем позиции от параллельного превышения возврата

    IF EXISTS (
        SELECT 1
        FROM new_return_lines n
        JOIN returns r ON r.return_id = n.return_id
        JOIN order_lines ol ON ol.order_line_id = n.order_line_id
        WHERE r.order_id <> ol.order_id OR NOT EXISTS (
            SELECT 1
            FROM issue_lines il
            JOIN order_issues oi ON oi.issue_id = il.issue_id
            WHERE il.order_line_id = n.order_line_id
            AND oi.order_id = r.order_id AND oi.status = 'проведён'::posting_status
        )
    ) THEN
        RAISE EXCEPTION 'Возврат должен относиться к выданной позиции этого заказа';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM (
            SELECT  rl.order_line_id,
                    COALESCE(
                    SUM(rl.quantity) FILTER (
                        WHERE r.status IN (
                        'создан'::return_status,
                        'принят'::return_status,
                        'возмещён'::return_status
                        )
                    ),
                    0
                    ) AS returned_quantity,
                    COALESCE((
                    SELECT SUM(il.quantity)
                    FROM issue_lines il
                    JOIN order_issues oi ON oi.issue_id = il.issue_id
                    WHERE il.order_line_id = rl.order_line_id
                        AND oi.status = 'проведён'::posting_status
                    ),
                    0
                    ) AS issued_quantity
            FROM return_lines rl
            JOIN returns r ON r.return_id = rl.return_id
            WHERE rl.order_line_id IN (
                SELECT DISTINCT n.order_line_id
                FROM new_return_lines n
            )
            GROUP BY rl.order_line_id
        ) totals
        WHERE totals.returned_quantity > totals.issued_quantity
    ) THEN
        RAISE EXCEPTION 'Количество возврата превышает невозвращённое количество по выданной позиции';
    END IF;

    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_return_lines_check_insert ON return_lines;
DROP TRIGGER IF EXISTS trg_return_lines_check_update ON return_lines;

CREATE TRIGGER trg_return_lines_check_insert
AFTER INSERT ON return_lines
REFERENCING NEW TABLE AS new_return_lines
FOR EACH STATEMENT
EXECUTE FUNCTION check_return_lines_statement();

CREATE TRIGGER trg_return_lines_check_update
AFTER UPDATE ON return_lines
REFERENCING NEW TABLE AS new_return_lines
FOR EACH STATEMENT
EXECUTE FUNCTION check_return_lines_statement();

CREATE OR REPLACE FUNCTION check_return_items_statement()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = citylinkory, public
AS $$
BEGIN
    PERFORM pi.item_id
    FROM product_items pi
    JOIN (
        SELECT DISTINCT n.item_id
        FROM new_return_items n
    ) n ON n.item_id = pi.item_id
    ORDER BY pi.item_id
    FOR UPDATE OF pi; -- не даём одновременно вернуть один экземпляр дважды

    IF EXISTS (
        SELECT 1
        FROM new_return_items n
        LEFT JOIN returns r ON r.return_id = n.return_id
        WHERE r.return_id IS NULL
           OR NOT EXISTS (
               -- выдача n.issue_id должна быть того же заказа и проведённой
               SELECT 1
               FROM order_issues oi
               WHERE oi.issue_id = n.issue_id
                 AND oi.order_id = r.order_id
                 AND oi.status = 'проведён'::posting_status
           )
           OR NOT EXISTS (
               SELECT 1
               FROM issue_items ii
               WHERE ii.issue_id = n.issue_id
                 AND ii.item_id  = n.item_id
           )
           OR NOT EXISTS (
               -- товар экземпляра должен быть сериализованным
               SELECT 1
               FROM product_items pi
               JOIN product_batches pb ON pb.batch_id = pi.batch_id
               JOIN products p ON p.product_id = pb.product_id
               JOIN product_categories pc ON pc.category_id = p.category_id
               WHERE pi.item_id = n.item_id
                 AND pc.is_serialized IS TRUE
           )
           OR NOT EXISTS (
               SELECT 1
               FROM product_items pi
               JOIN product_batches pb ON pb.batch_id = pi.batch_id
               JOIN order_lines ol ON ol.product_id = pb.product_id
                                  AND ol.order_id = r.order_id
               JOIN return_lines rl ON rl.return_id = n.return_id
                                   AND rl.order_line_id = ol.order_line_id
               WHERE pi.item_id = n.item_id
           )
    ) THEN
        RAISE EXCEPTION 'Экземпляр не соответствует выданному товару этого заказа';
    END IF;

    IF EXISTS (
        SELECT ri.item_id
        FROM return_items ri
        JOIN returns r ON r.return_id = ri.return_id
        WHERE ri.item_id IN (SELECT n.item_id FROM new_return_items n)
          AND r.status IN (
              'создан'::return_status,
              'принят'::return_status,
              'возмещён'::return_status
          )
        GROUP BY ri.item_id
        HAVING COUNT(*) > 1
    ) THEN
        RAISE EXCEPTION 'Этот серийный экземпляр уже указан в другом действующем возврате';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM new_return_items n
        JOIN returns r ON r.return_id = n.return_id
        JOIN product_items pi ON pi.item_id = n.item_id
        JOIN product_batches pb ON pb.batch_id = pi.batch_id
        JOIN order_lines ol ON ol.order_id = r.order_id
                           AND ol.product_id = pb.product_id
        JOIN return_lines rl ON rl.return_id = n.return_id
                            AND rl.order_line_id = ol.order_line_id
        WHERE (
            SELECT COUNT(*)
            FROM return_items ri2
            JOIN product_items pi2 ON pi2.item_id = ri2.item_id
            JOIN product_batches pb2 ON pb2.batch_id = pi2.batch_id
            WHERE ri2.return_id = n.return_id
              AND pb2.product_id = pb.product_id
        ) <> rl.quantity
    ) THEN
        RAISE EXCEPTION 'Количество серийных экземпляров не совпадает с количеством в строке возврата';
    END IF;

    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_return_items_check_insert ON return_items;
DROP TRIGGER IF EXISTS trg_return_items_check_update ON return_items;

CREATE TRIGGER trg_return_items_check_insert
AFTER INSERT ON return_items
REFERENCING NEW TABLE AS new_return_items
FOR EACH STATEMENT
EXECUTE FUNCTION check_return_items_statement();

CREATE TRIGGER trg_return_items_check_update
AFTER UPDATE ON return_items
REFERENCING NEW TABLE AS new_return_items
FOR EACH STATEMENT
EXECUTE FUNCTION check_return_items_statement();
