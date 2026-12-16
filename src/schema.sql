BEGIN;
CREATE EXTENSION IF NOT EXISTS btree_gist WITH SCHEMA public;
CREATE SCHEMA citylinkory;
SET LOCAL search_path TO citylinkory, public; --

CREATE TYPE activity_status AS ENUM ('активен', 'неактивен');
CREATE TYPE product_status AS ENUM ('в продаже', 'выведен из продажи');
CREATE TYPE supplier_status AS ENUM ('активен', 'приостановлен', 'прекращён');
CREATE TYPE supply_status AS ENUM ('черновик', 'проведена', 'отменена');
CREATE TYPE item_status AS ENUM ('на хранении', 'в пути', 'продан', 'возвращён', 'в сервисе', 'списан');
CREATE TYPE contract_status AS ENUM ('проект', 'действует', 'приостановлен', 'расторгнут', 'истёк');
CREATE TYPE order_status AS ENUM ('создан', 'подтверждён', 'в пути', 'готов к выдаче', 'выдан частично', 'закрыт', 'отменён');
CREATE TYPE reserve_status AS ENUM ('активен', 'отгружен', 'в пункте', 'исполнен', 'истёк', 'отменён');
CREATE TYPE transfer_direction AS ENUM ('на пункт', 'на склад');
CREATE TYPE transfer_status AS ENUM ('создано', 'отправлено', 'принято частично', 'принято полностью', 'отменено');
CREATE TYPE posting_status AS ENUM ('проведён', 'аннулирован');
CREATE TYPE return_status AS ENUM ('создан', 'принят', 'возмещён', 'отклонён');
CREATE TYPE warranty_status AS ENUM ('принято', 'диагностика', 'ремонт', 'замена', 'отказ', 'закрыто');
CREATE TYPE employee_status AS ENUM ('работает', 'уволен');
CREATE TYPE currency_code AS ENUM ('RUB');

-- E19/Категория товара
CREATE TABLE product_categories (
    category_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (category_id > 0), --
    name varchar(200) NOT NULL UNIQUE,
    is_serialized boolean NOT NULL,
    warranty_months integer NOT NULL CHECK (warranty_months >= 0)
);

-- E2/Поставщик
CREATE TABLE suppliers (
    supplier_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (supplier_id > 0),
    name varchar(200) NOT NULL,
    inn varchar(50) NOT NULL UNIQUE,
    status supplier_status NOT NULL
);

-- E5/Регион
CREATE TABLE regions (
    region_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (region_id > 0),
    name varchar(200) NOT NULL UNIQUE,
    status activity_status NOT NULL
);

-- E7/Корпоративный клиент
CREATE TABLE corporate_clients (
    corporate_client_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (corporate_client_id > 0),
    name varchar(200) NOT NULL,
    inn varchar(50) NOT NULL UNIQUE,
    status activity_status NOT NULL
);

-- E21/Частный клиент
CREATE TABLE private_clients (
    private_client_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (private_client_id > 0),
    full_name varchar(200) NOT NULL,
    phone varchar(50) NOT NULL UNIQUE,
    status activity_status NOT NULL
);

-- E22/Сотрудник
CREATE TABLE employees (
    employee_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (employee_id > 0),
    employee_number varchar(50) NOT NULL UNIQUE,
    full_name varchar(200) NOT NULL,
    status employee_status NOT NULL
);

-- E1/Товар
CREATE TABLE products (
    product_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (product_id > 0),
    sku varchar(50) NOT NULL UNIQUE,
    name varchar(200) NOT NULL,
    category_id bigint NOT NULL REFERENCES product_categories(category_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    status product_status NOT NULL
);

-- E10/Склад
CREATE TABLE warehouses (
    warehouse_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (warehouse_id > 0),
    name varchar(200) NOT NULL UNIQUE,
    region_id bigint NOT NULL REFERENCES regions(region_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    capacity integer NOT NULL CHECK (capacity >= 0),
    status activity_status NOT NULL
);

-- E11/Пункт самовывоза
CREATE TABLE pickup_points (
    pickup_point_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (pickup_point_id > 0),
    name varchar(200) NOT NULL UNIQUE,
    region_id bigint NOT NULL REFERENCES regions(region_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    capacity integer NOT NULL CHECK (capacity >= 0),
    storage_days integer NOT NULL CHECK (storage_days >= 0),
    status activity_status NOT NULL
);

-- E20/Поставка
CREATE TABLE supplies (
    supply_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (supply_id > 0),
    supply_number varchar(50) NOT NULL UNIQUE,
    supplier_id bigint NOT NULL REFERENCES suppliers(supplier_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    warehouse_id bigint NOT NULL REFERENCES warehouses(warehouse_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    supply_date date NOT NULL CHECK (supply_date BETWEEN DATE '2000-01-01' AND DATE '2100-12-31'),
    status supply_status NOT NULL
);

-- E3/Партия товара
CREATE TABLE product_batches (
    batch_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (batch_id > 0),
    product_id bigint NOT NULL REFERENCES products(product_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    batch_number varchar(50) NOT NULL,
    supply_id bigint NOT NULL REFERENCES supplies(supply_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    quantity integer NOT NULL CHECK (quantity > 0),
    UNIQUE (product_id, batch_number)
);

-- E4/Экземпляр товара
CREATE TABLE product_items (
    item_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (item_id > 0),
    serial_number varchar(50) NOT NULL,
    batch_id bigint NOT NULL REFERENCES product_batches(batch_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    warehouse_id bigint REFERENCES warehouses(warehouse_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    pickup_point_id bigint REFERENCES pickup_points(pickup_point_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    status item_status NOT NULL,
    CHECK (num_nonnulls(warehouse_id, pickup_point_id) <= 1),
    CHECK (status <> 'в пути' OR num_nonnulls(warehouse_id, pickup_point_id) = 0),
    CHECK (status <> 'на хранении' OR num_nonnulls(warehouse_id, pickup_point_id) = 1)
);
CREATE UNIQUE INDEX uq_product_items_active_serial
    ON product_items(serial_number) WHERE status <> 'списан';

-- E6/Цена
CREATE TABLE prices (
    price_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (price_id > 0),
    product_id bigint NOT NULL REFERENCES products(product_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    region_id bigint NOT NULL REFERENCES regions(region_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    start_date date NOT NULL CHECK (start_date BETWEEN DATE '2000-01-01' AND DATE '2100-12-31'),
    end_date date CHECK (end_date BETWEEN DATE '2000-01-01' AND DATE '2100-12-31'),
    amount numeric(14,2) NOT NULL CHECK (amount >= 0),
    UNIQUE (product_id, region_id, start_date),
    CHECK (end_date IS NULL OR end_date >= start_date),
    CONSTRAINT prices_no_overlap EXCLUDE USING gist (
        product_id WITH =, region_id WITH =,
        daterange(start_date, end_date, '[]') WITH &&
    )
);

-- E8/Корпоративный договор
CREATE TABLE corporate_contracts (
    contract_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (contract_id > 0),
    contract_number varchar(50) NOT NULL UNIQUE,
    corporate_client_id bigint NOT NULL REFERENCES corporate_clients(corporate_client_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    start_date date NOT NULL CHECK (start_date BETWEEN DATE '2000-01-01' AND DATE '2100-12-31'),
    end_date date CHECK (end_date BETWEEN DATE '2000-01-01' AND DATE '2100-12-31'),
    payment_delay_days integer NOT NULL CHECK (payment_delay_days >= 0),
    discount_percent integer NOT NULL CHECK (discount_percent BETWEEN 0 AND 100),
    status contract_status NOT NULL,
    CHECK (end_date IS NULL OR end_date >= start_date)
);
CREATE UNIQUE INDEX uq_corporate_contracts_active_client
    ON corporate_contracts(corporate_client_id) WHERE status = 'действует';

-- E9/Лимит задолженности
CREATE TABLE credit_limits (
    limit_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (limit_id > 0),
    contract_id bigint NOT NULL REFERENCES corporate_contracts(contract_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    start_date date NOT NULL CHECK (start_date BETWEEN DATE '2000-01-01' AND DATE '2100-12-31'),
    end_date date CHECK (end_date BETWEEN DATE '2000-01-01' AND DATE '2100-12-31'),
    amount numeric(14,2) NOT NULL CHECK (amount >= 0),
    currency currency_code NOT NULL DEFAULT 'RUB',
    UNIQUE (contract_id, start_date),
    CHECK (end_date IS NULL OR end_date >= start_date),
    CONSTRAINT credit_limits_no_overlap EXCLUDE USING gist (
        contract_id WITH =, daterange(start_date, end_date, '[]') WITH &&
    )
);

-- E12/Заказ
CREATE TABLE orders (
    order_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (order_id > 0),
    order_number varchar(50) NOT NULL UNIQUE,
    created_at timestamptz NOT NULL CHECK (created_at >= TIMESTAMPTZ '2000-01-01 00:00:00+00'),
    private_client_id bigint REFERENCES private_clients(private_client_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    contract_id bigint REFERENCES corporate_contracts(contract_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    pickup_point_id bigint REFERENCES pickup_points(pickup_point_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    warehouse_id bigint REFERENCES warehouses(warehouse_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    employee_id bigint NOT NULL REFERENCES employees(employee_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    status order_status NOT NULL,
    payment_due_date date CHECK (payment_due_date BETWEEN DATE '2000-01-01' AND DATE '2100-12-31'),
    CHECK (num_nonnulls(private_client_id, contract_id) = 1),
    CHECK (num_nonnulls(pickup_point_id, warehouse_id) = 1)
);

-- E13/Позиция заказа
CREATE TABLE order_lines (
    order_line_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (order_line_id > 0),
    order_id bigint NOT NULL REFERENCES orders(order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    product_id bigint NOT NULL REFERENCES products(product_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    quantity integer NOT NULL CHECK (quantity > 0),
    price numeric(14,2) NOT NULL CHECK (price >= 0),
    UNIQUE (order_id, product_id)
);

-- E14/Резерв
CREATE TABLE reserves (
    reserve_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (reserve_id > 0),
    order_line_id bigint NOT NULL REFERENCES order_lines(order_line_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    warehouse_id bigint NOT NULL REFERENCES warehouses(warehouse_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    quantity integer NOT NULL CHECK (quantity > 0),
    created_at timestamptz NOT NULL CHECK (created_at >= TIMESTAMPTZ '2000-01-01 00:00:00+00'),
    expires_at timestamptz NOT NULL CHECK (expires_at >= TIMESTAMPTZ '2000-01-01 00:00:00+00'),
    status reserve_status NOT NULL,
    CHECK (expires_at > created_at),
    UNIQUE (reserve_id, order_line_id)
);

-- E15/Перемещение
CREATE TABLE transfers (
    transfer_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (transfer_id > 0),
    transfer_number varchar(50) NOT NULL UNIQUE,
    warehouse_id bigint NOT NULL REFERENCES warehouses(warehouse_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    pickup_point_id bigint NOT NULL REFERENCES pickup_points(pickup_point_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    order_id bigint REFERENCES orders(order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    employee_id bigint NOT NULL REFERENCES employees(employee_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    direction transfer_direction NOT NULL,
    sent_at timestamptz CHECK (sent_at >= TIMESTAMPTZ '2000-01-01 00:00:00+00'),
    status transfer_status NOT NULL,
    CHECK (status NOT IN ('отправлено', 'принято частично', 'принято полностью') OR sent_at IS NOT NULL)
);

-- E16/Приёмка перемещения
CREATE TABLE transfer_receipts (
    receipt_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (receipt_id > 0),
    receipt_number varchar(50) NOT NULL UNIQUE,
    transfer_id bigint NOT NULL REFERENCES transfers(transfer_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    employee_id bigint NOT NULL REFERENCES employees(employee_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    received_at timestamptz NOT NULL CHECK (received_at >= TIMESTAMPTZ '2000-01-01 00:00:00+00')
);

-- E17/Возврат
CREATE TABLE returns (
    return_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (return_id > 0),
    return_number varchar(50) NOT NULL UNIQUE,
    order_id bigint NOT NULL REFERENCES orders(order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    employee_id bigint NOT NULL REFERENCES employees(employee_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    returned_at timestamptz NOT NULL CHECK (returned_at >= TIMESTAMPTZ '2000-01-01 00:00:00+00'),
    reason varchar(2000) NOT NULL,
    status return_status NOT NULL
);

-- E18/Гарантийное обращение
CREATE TABLE warranty_claims (
    claim_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (claim_id > 0),
    claim_number varchar(50) NOT NULL UNIQUE,
    order_line_id bigint NOT NULL REFERENCES order_lines(order_line_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    item_id bigint REFERENCES product_items(item_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    batch_id bigint REFERENCES product_batches(batch_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    claimed_at timestamptz NOT NULL CHECK (claimed_at >= TIMESTAMPTZ '2000-01-01 00:00:00+00'),
    defect_description varchar(2000) NOT NULL,
    status warranty_status NOT NULL,
    CHECK (num_nonnulls(item_id, batch_id) = 1)
);

-- E23/Выдача заказа
CREATE TABLE order_issues (
    issue_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (issue_id > 0),
    issue_number varchar(50) NOT NULL UNIQUE,
    order_id bigint NOT NULL REFERENCES orders(order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    issued_at timestamptz NOT NULL CHECK (issued_at >= TIMESTAMPTZ '2000-01-01 00:00:00+00'),
    status posting_status NOT NULL
);

-- E24/Оплата
CREATE TABLE payments (
    payment_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY CHECK (payment_id > 0),
    payment_number varchar(50) NOT NULL UNIQUE,
    order_id bigint NOT NULL REFERENCES orders(order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    paid_at timestamptz NOT NULL CHECK (paid_at >= TIMESTAMPTZ '2000-01-01 00:00:00+00'),
    amount numeric(14,2) NOT NULL CHECK (amount >= 0),
    status posting_status NOT NULL
);

-- E25/Остаток на складе
CREATE TABLE warehouse_stock (
    product_id bigint REFERENCES products(product_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    warehouse_id bigint REFERENCES warehouses(warehouse_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    quantity integer NOT NULL CHECK (quantity >= 0),
    PRIMARY KEY (product_id, warehouse_id)
);

-- E26/Остаток в пункте
CREATE TABLE pickup_point_stock (
    product_id bigint REFERENCES products(product_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    pickup_point_id bigint REFERENCES pickup_points(pickup_point_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    quantity integer NOT NULL CHECK (quantity >= 0),
    PRIMARY KEY (product_id, pickup_point_id)
);

-- E27/Строка перемещения
CREATE TABLE transfer_lines (
    transfer_id bigint REFERENCES transfers(transfer_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    product_id bigint REFERENCES products(product_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    quantity integer NOT NULL CHECK (quantity > 0),
    PRIMARY KEY (transfer_id, product_id)
);

-- E28/Экземпляр в перемещении
CREATE TABLE transfer_items (
    transfer_id bigint REFERENCES transfers(transfer_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    item_id bigint REFERENCES product_items(item_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    PRIMARY KEY (transfer_id, item_id)
);

-- E29/Строка приёмки
CREATE TABLE receipt_lines (
    receipt_id bigint REFERENCES transfer_receipts(receipt_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    product_id bigint REFERENCES products(product_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    received_quantity integer NOT NULL CHECK (received_quantity >= 0),
    discrepancy_note varchar(2000),
    PRIMARY KEY (receipt_id, product_id)
);

-- E30/Экземпляр в приёмке
CREATE TABLE receipt_items (
    receipt_id bigint REFERENCES transfer_receipts(receipt_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    item_id bigint REFERENCES product_items(item_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    PRIMARY KEY (receipt_id, item_id)
);

-- E31/Позиция выдачи
CREATE TABLE issue_lines (
    issue_id bigint REFERENCES order_issues(issue_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    order_line_id bigint REFERENCES order_lines(order_line_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    quantity integer NOT NULL CHECK (quantity > 0),
    PRIMARY KEY (issue_id, order_line_id)
);

-- E32/Экземпляр в выдаче
CREATE TABLE issue_items (
    issue_id bigint REFERENCES order_issues(issue_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    item_id bigint REFERENCES product_items(item_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    PRIMARY KEY (issue_id, item_id)
);

-- E33/Позиция возврата
CREATE TABLE return_lines (
    return_id bigint REFERENCES returns(return_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    order_line_id bigint REFERENCES order_lines(order_line_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    quantity integer NOT NULL CHECK (quantity > 0),
    amount numeric(14,2) NOT NULL CHECK (amount >= 0),
    is_usable boolean NOT NULL,
    PRIMARY KEY (return_id, order_line_id)
);

-- E34/Экземпляр в возврате
CREATE TABLE return_items (
    return_id bigint REFERENCES returns(return_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    item_id bigint REFERENCES product_items(item_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    issue_id bigint NOT NULL,
    PRIMARY KEY (return_id, item_id),
    FOREIGN KEY (issue_id, item_id)
        REFERENCES issue_items(issue_id, item_id)
        ON DELETE RESTRICT ON UPDATE RESTRICT
);

-- E35/История изменения статусов заказов
CREATE TABLE order_status_history (
    order_id bigint NOT NULL REFERENCES orders(order_id) ON DELETE RESTRICT ON UPDATE RESTRICT,
    changed_at timestamptz NOT NULL,
    status order_status NOT NULL,
    PRIMARY KEY (order_id, changed_at)
);

-- E36/Из каких резервов выполнена каждая строка выдачи
CREATE TABLE reserve_issue_allocations (
    issue_id bigint NOT NULL,
    order_line_id bigint NOT NULL,
    reserve_id bigint NOT NULL,
    quantity integer NOT NULL CHECK (quantity > 0),
    PRIMARY KEY (issue_id, order_line_id, reserve_id),
    FOREIGN KEY (issue_id, order_line_id) REFERENCES issue_lines(issue_id, order_line_id),
    FOREIGN KEY (reserve_id, order_line_id) REFERENCES reserves(reserve_id, order_line_id)
);

CREATE VIEW reserve_balances AS
SELECT r.reserve_id, r.order_line_id, ol.product_id, r.warehouse_id,
       r.quantity AS reserved_quantity, r.created_at, r.expires_at, r.status,
       COALESCE(i.issued_quantity, 0) AS issued_quantity,
       r.quantity - COALESCE(i.issued_quantity, 0) AS remaining_quantity
FROM reserves r
JOIN order_lines ol ON ol.order_line_id = r.order_line_id
LEFT JOIN (
    SELECT a.reserve_id, SUM(a.quantity) AS issued_quantity
    FROM reserve_issue_allocations a
    JOIN order_issues oi ON oi.issue_id = a.issue_id
    WHERE oi.status = 'проведён'
    GROUP BY a.reserve_id
) i ON i.reserve_id = r.reserve_id;

CREATE VIEW warehouse_available_stock AS
SELECT ws.product_id, ws.warehouse_id, ws.quantity AS physical_quantity,
       COALESCE(r.reserved_quantity, 0) AS reserved_quantity,
       ws.quantity - COALESCE(r.reserved_quantity, 0) AS available_quantity
FROM warehouse_stock ws
LEFT JOIN (
    SELECT product_id, warehouse_id, SUM(remaining_quantity) AS reserved_quantity
    FROM reserve_balances
    WHERE status = 'активен'
    GROUP BY product_id, warehouse_id
) r ON r.product_id = ws.product_id AND r.warehouse_id = ws.warehouse_id;

COMMIT;
