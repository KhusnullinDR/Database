BEGIN;

INSERT INTO citylinkory.product_categories
    (category_id, name, is_serialized, warranty_months)
OVERRIDING SYSTEM VALUE VALUES
    (1, 'Ноутбуки', TRUE, 24),
    (2, 'Смартфоны', TRUE, 12),
    (3, 'Кабели и адаптеры', FALSE, 12),
    (4, 'Аксессуары и периферия', FALSE, 12);

SELECT setval(
    pg_get_serial_sequence('citylinkory.product_categories', 'category_id'),
    (SELECT max(category_id) FROM citylinkory.product_categories)
);

INSERT INTO citylinkory.regions (region_id, name, status)
OVERRIDING SYSTEM VALUE VALUES
    (1, 'Москва', 'активен'),
    (2, 'Санкт-Петербург', 'активен'),
    (3, 'Казань', 'активен');

SELECT setval(
    pg_get_serial_sequence('citylinkory.regions', 'region_id'),
    (SELECT max(region_id) FROM citylinkory.regions)
);

COMMIT;
