#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Генератор реалистичных тестовых данных для магазина «Ситилинкоры».

Генератор использует только стандартную библиотеку Python. Он создаёт SQL-файл
с COPY-блоками для psql и JSON-манифест контрольных сценариев.

--scale N добавляет N независимых наборов магазина: новые товары, клиентов,
поставщиков, склады, пункты, документы и события. Это не копирование строк.
Категории и три географических региона являются общими справочниками.
"""
from __future__ import annotations

import argparse
import csv
import json
import random
import sys
from collections import Counter, defaultdict
from datetime import date, timedelta
from decimal import Decimal, ROUND_HALF_UP
from pathlib import Path
from typing import Any

DEFAULT_SEED = 83
DEFAULT_SCALE = 1
MAX_SCALE = 50

# Четыре категории и три региона — общие справочники из seed.sql.
FIXED_COUNTS = {
    "product_categories": 4,
    "regions": 3,
}

# Явный паспорт количества строк на один масштабный набор.
# Суммы операционных таблиц следуют из квот сценариев ниже.
DEFAULT_ROWS_PER_SCALE = {
    "suppliers": 6,
    "corporate_clients": 65,
    "private_clients": 300,
    "employees": 12,
    "products": 20,
    "warehouses": 6,
    "pickup_points": 6,
    "prices": 240,
    "corporate_contracts": 64,
    "credit_limits": 128,
    "supplies": 8,
    "product_batches": 120,
    "product_items": 1230,
    "orders": 1205,
    "order_status_history": 4447,
    "order_lines": 1805,
    "reserves": 1802,
    "transfers": 844,
    "transfer_receipts": 782,
    "returns": 60,
    "warranty_claims": 60,
    "order_issues": 642,
    "payments": 643,
    "warehouse_stock": 120,
    "pickup_point_stock": 120,
    "transfer_lines": 1284,
    "transfer_items": 611,
    "receipt_lines": 1192,
    "receipt_items": 566,
    "issue_lines": 961,
    "issue_items": 465,
    "return_lines": 60,
    "return_items": 30,
    "reserve_issue_allocations": 961,
}

SCENARIO_COUNTS = {
    "created": 100,
    "cancelled": 60,
    "expired_reserve": 60,
    "confirmed": 100,
    "sent": 60,
    "partial_receipt": 60,
    "ready": 120,
    "partial_issue": 60,
    "paid": 400,
    "corporate_debt": 60,
    "return": 60,
    "warranty": 60,
}
MOVED_SCENARIOS = {
    "sent", "partial_receipt", "ready", "partial_issue",
    "paid", "corporate_debt", "return", "warranty",
}
ISSUE_SCENARIOS = {"partial_issue", "paid", "corporate_debt", "return", "warranty"}

# Порядок важен: таблица должна загружаться после всех таблиц, на которые
# ссылаются её внешние ключи.
TABLE_COLUMNS: dict[str, list[str]] = {
    "suppliers": ["supplier_id", "name", "inn", "status"],
    "corporate_clients": ["corporate_client_id", "name", "inn", "status"],
    "private_clients": ["private_client_id", "full_name", "phone", "status"],
    "employees": ["employee_id", "employee_number", "full_name", "status"],
    "products": ["product_id", "sku", "name", "category_id", "status"],
    "warehouses": ["warehouse_id", "name", "region_id", "capacity", "status"],
    "pickup_points": ["pickup_point_id", "name", "region_id", "capacity", "storage_days", "status"],
    "supplies": ["supply_id", "supply_number", "supplier_id", "warehouse_id", "supply_date", "status"],
    "product_batches": ["batch_id", "product_id", "batch_number", "supply_id", "quantity"],
    "product_items": ["item_id", "serial_number", "batch_id", "warehouse_id", "pickup_point_id", "status"],
    "prices": ["price_id", "product_id", "region_id", "start_date", "end_date", "amount"],
    "corporate_contracts": ["contract_id", "contract_number", "corporate_client_id", "start_date", "end_date", "payment_delay_days", "discount_percent", "status"],
    "credit_limits": ["limit_id", "contract_id", "start_date", "end_date", "amount", "currency"],
    "orders": ["order_id", "order_number", "created_at", "private_client_id", "contract_id", "pickup_point_id", "employee_id", "status", "payment_due_date", "warehouse_id"],
    "order_status_history": ["order_id", "changed_at", "status"],
    "order_lines": ["order_line_id", "order_id", "product_id", "quantity", "price"],
    "reserves": ["reserve_id", "order_line_id", "warehouse_id", "quantity", "created_at", "expires_at", "status"],
    "transfers": ["transfer_id", "transfer_number", "warehouse_id", "pickup_point_id", "order_id", "employee_id", "direction", "sent_at", "status"],
    "transfer_receipts": ["receipt_id", "receipt_number", "transfer_id", "employee_id", "received_at"],
    "returns": ["return_id", "return_number", "order_id", "employee_id", "returned_at", "reason", "status"],
    "warranty_claims": ["claim_id", "claim_number", "order_line_id", "item_id", "batch_id", "claimed_at", "defect_description", "status"],
    "order_issues": ["issue_id", "issue_number", "order_id", "issued_at", "status"],
    "payments": ["payment_id", "payment_number", "order_id", "paid_at", "amount", "status"],
    "warehouse_stock": ["product_id", "warehouse_id", "quantity"],
    "pickup_point_stock": ["product_id", "pickup_point_id", "quantity"],
    "transfer_lines": ["transfer_id", "product_id", "quantity"],
    "transfer_items": ["transfer_id", "item_id"],
    "receipt_lines": ["receipt_id", "product_id", "received_quantity", "discrepancy_note"],
    "receipt_items": ["receipt_id", "item_id"],
    "issue_lines": ["issue_id", "order_line_id", "quantity"],
    "issue_items": ["issue_id", "item_id"],
    "return_lines": ["return_id", "order_line_id", "quantity", "amount", "is_usable"],
    "return_items": ["return_id", "item_id", "issue_id"],
    "reserve_issue_allocations": ["issue_id", "order_line_id", "reserve_id", "quantity"],
}
IDENTITY_TABLES = {
    "suppliers", "corporate_clients", "private_clients", "employees", "products",
    "warehouses", "pickup_points", "supplies", "product_batches", "product_items",
    "prices", "corporate_contracts", "credit_limits", "orders", "order_lines",
    "reserves", "transfers", "transfer_receipts", "returns", "warranty_claims",
    "order_issues", "payments",
}

FIRST_NAMES_M = ["Александр", "Дмитрий", "Максим", "Иван", "Артём", "Михаил", "Никита", "Егор", "Илья", "Кирилл", "Роман", "Денис", "Павел", "Андрей", "Сергей", "Тимофей", "Матвей", "Владимир", "Константин", "Олег"]
FIRST_NAMES_F = ["Анна", "Мария", "Екатерина", "Анастасия", "Дарья", "Елизавета", "Полина", "Виктория", "Александра", "София", "Ксения", "Валерия", "Алина", "Ирина", "Ольга", "Наталья", "Татьяна", "Юлия", "Вероника", "Ева"]
LAST_NAMES_M = ["Иванов", "Петров", "Смирнов", "Соколов", "Волков", "Морозов", "Новиков", "Фёдоров", "Михайлов", "Кузнецов", "Попов", "Лебедев", "Козлов", "Семёнов", "Егоров", "Павлов", "Степанов", "Николаев", "Орлов", "Андреев"]
PATRONYMICS_M = ["Александрович", "Дмитриевич", "Сергеевич", "Андреевич", "Иванович", "Михайлович", "Владимирович", "Олегович", "Павлович", "Романович", "Евгеньевич", "Артёмович"]
PATRONYMICS_F = ["Александровна", "Дмитриевна", "Сергеевна", "Андреевна", "Ивановна", "Михайловна", "Владимировна", "Олеговна", "Павловна", "Романовна", "Евгеньевна", "Артёмовна"]
COMPANY_ADJECTIVES = ["Вектор", "Горизонт", "Импульс", "Орбита", "Профи", "Спектр", "Альянс", "Премьер", "Сигма", "Форвард", "Меридиан", "Партнёр", "Техно", "Оптима", "Ресурс", "Сфера"]
COMPANY_NOUNS = ["Трейд", "Сервис", "Системы", "Комплект", "Снабжение", "Технологии", "Групп", "Поставка", "Решения", "Инжиниринг", "Маркет", "Электроника"]
CITIES = ["Москва", "Санкт-Петербург", "Казань"]

LAPTOP_BRANDS = ["Lenovo", "ASUS", "HP", "Acer", "Dell", "MSI", "Huawei", "Honor", "Apple", "Thunderobot"]
LAPTOP_LINES = ["IdeaPad Slim", "VivoBook", "Pavilion", "Aspire", "Inspiron", "Modern", "MateBook", "MagicBook", "MacBook Air", "Book Pro"]
PHONE_BRANDS = ["Samsung", "Xiaomi", "Apple", "Google", "HONOR", "OnePlus", "realme", "Motorola", "Nothing", "HUAWEI"]
PHONE_LINES = ["Galaxy A", "Redmi Note", "iPhone", "Pixel", "Magic", "Nord", "Number", "Edge", "Phone", "Nova"]
ACCESSORY_BRANDS = ["Logitech", "UGREEN", "Baseus", "Anker", "TP-Link", "Kingston", "A4Tech", "Razer", "JBL", "Xiaomi"]
CABLE_TYPES = ["USB-C кабель", "HDMI кабель", "сетевой адаптер", "зарядное устройство", "USB-хаб", "кардридер", "патч-корд", "переходник USB-C"]
ACCESSORY_TYPES = ["беспроводная мышь", "механическая клавиатура", "гарнитура", "веб-камера", "внешний SSD", "коврик для мыши", "подставка для ноутбука", "Bluetooth-адаптер"]


def fio(rng: random.Random) -> str:
    female = rng.random() < 0.48
    first = rng.choice(FIRST_NAMES_F if female else FIRST_NAMES_M)
    surname = rng.choice(LAST_NAMES_M)
    if female and surname.endswith("в"):
        surname += "а"
    patronymic = rng.choice(PATRONYMICS_F if female else PATRONYMICS_M)
    return f"{surname} {first} {patronymic}"


def company_name(rng: random.Random, index: int, prefix: str = "ООО") -> str:
    return f"{prefix} «{rng.choice(COMPANY_ADJECTIVES)} {rng.choice(COMPANY_NOUNS)} {index:04d}»"


def product_name(rng: random.Random, category_slot: int, index: int, cohort: int) -> str:
    revision = 2024 + (cohort % 3)
    if category_slot == 0:
        brand = LAPTOP_BRANDS[index % len(LAPTOP_BRANDS)]
        line = LAPTOP_LINES[index % len(LAPTOP_LINES)]
        model_code = 500 + cohort * 20 + index
        return f"{brand} {line} {rng.choice(['14', '15.6', '16'])} M{model_code} ({revision})"
    if category_slot == 1:
        brand = PHONE_BRANDS[index % len(PHONE_BRANDS)]
        line = PHONE_LINES[index % len(PHONE_LINES)]
        model_code = 30 + cohort * 10 + index
        return f"{brand} {line} {model_code} {rng.choice(['5G', '128 ГБ', '256 ГБ'])}"
    if category_slot == 2:
        brand = ACCESSORY_BRANDS[index % len(ACCESSORY_BRANDS)]
        model_code = f"C{cohort + 1:02d}-{index + 1:02d}"
        return f"{brand} {rng.choice(CABLE_TYPES)} {rng.choice(['1 м', '1.5 м', '2 м', '3 м'])} {rng.choice(['60 Вт', '100 Вт', '4K', '10 Гбит/с'])} {model_code}"
    brand = ACCESSORY_BRANDS[index % len(ACCESSORY_BRANDS)]
    model_code = f"A{cohort + 1:02d}-{index + 1:02d}"
    return f"{brand} {rng.choice(ACCESSORY_TYPES)} {rng.choice(['M1', 'M2', 'Pro', 'Plus', 'Wireless', 'RGB'])} {model_code}"


def iso_ts(day: date, hour: int = 12) -> str:
    return f"{day.isoformat()} {hour:02d}:00:00+00"


def money(value: Decimal | int | float) -> str:
    return str(Decimal(value).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP))


def price_for(base: Decimal, region_id: int, order_day: date, current_year: int, discount: int) -> Decimal:
    years_ago = max(0, min(3, current_year - order_day.year))
    historical_factor = [Decimal("1.00"), Decimal("0.93"), Decimal("0.86"), Decimal("0.79")][years_ago]
    regional_factor = [Decimal("1.00"), Decimal("1.035"), Decimal("1.07")][region_id - 1]
    value = base * historical_factor * regional_factor * (Decimal(100 - discount) / Decimal(100))
    return value.quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)


class Dataset:
    def __init__(self) -> None:
        self.rows: dict[str, list[tuple[Any, ...]]] = {name: [] for name in TABLE_COLUMNS}

    def add(self, table: str, *values: Any) -> int | None:
        if table in IDENTITY_TABLES:
            ident = len(self.rows[table]) + 1
            row = (ident, *values)
            self.rows[table].append(row)
            return ident
        self.rows[table].append(tuple(values))
        return None


def make_scenario_orders(rng: random.Random) -> list[tuple[str, int]]:
    one_line: list[str] = []
    two_line: list[str] = []
    for scenario, total in SCENARIO_COUNTS.items():
        one_line.extend([scenario] * (total // 2))
        two_line.extend([scenario] * (total // 2))
    rng.shuffle(one_line)
    rng.shuffle(two_line)
    return [(scenario, 1) for scenario in one_line] + [(scenario, 2) for scenario in two_line]


def generate_cohort(ds: Dataset, cohort: int, seed: int, as_of: date) -> dict[str, Any]:
    rng = random.Random(seed)
    ids: dict[str, list[int]] = defaultdict(list)

    # 1. Поставщики, клиенты и сотрудники.
    supplier_statuses = ["активен"] * 4 + ["приостановлен", "прекращён"]
    rng.shuffle(supplier_statuses)
    suppliers = []
    for i, status in enumerate(supplier_statuses, 1):
        sid = ds.add("suppliers", company_name(rng, cohort * 100 + i, "ООО"),
                     f"770{cohort:03d}{i:06d}", status)
        suppliers.append(sid)
    ids["suppliers"] = suppliers
    active_suppliers = [sid for sid, st in zip(suppliers, supplier_statuses) if st == "активен"]

    corporate_clients = []
    for i in range(1, 66):
        status = "неактивен" if i > 60 else "активен"
        cid = ds.add("corporate_clients", company_name(rng, cohort * 1000 + i),
                     f"781{cohort:03d}{i:06d}", status)
        corporate_clients.append(cid)
    ids["corporate_clients"] = corporate_clients
    active_corporate_clients = corporate_clients[:60]

    private_clients = []
    active_private_clients = []
    for i in range(1, 301):
        status = "неактивен" if i % 25 == 0 else "активен"
        pid = ds.add("private_clients", fio(rng), f"+79{cohort:02d}{i:08d}", status)
        private_clients.append(pid)
        if status == "активен":
            active_private_clients.append(pid)
    ids["private_clients"] = private_clients

    employees = []
    active_employees = []
    for i in range(1, 13):
        status = "уволен" if i == 12 else "работает"
        eid = ds.add("employees", f"EMP-{cohort + 1:03d}-{i:03d}", fio(rng), status)
        employees.append(eid)
        if status == "работает":
            active_employees.append(eid)
    ids["employees"] = employees

    # 2. Каталог: 10 серийных и 10 количественных товаров.
    products: list[int] = []
    serial_products: list[int] = []
    bulk_products: list[int] = []
    product_base_price: dict[int, Decimal] = {}
    product_category: dict[int, int] = {}
    for i in range(20):
        category_id = 1 if i < 5 else 2 if i < 10 else 3 if i < 15 else 4
        category_slot = category_id - 1
        name = product_name(rng, category_slot, i, cohort)
        # Последний товар каждого набора выведен из продажи и не участвует в заказах.
        status = "выведен из продажи" if i == 19 else "в продаже"
        pid = ds.add("products", f"SKU-{cohort + 1:03d}-{i + 1:03d}", name,
                     category_id, status)
        products.append(pid)
        product_category[pid] = category_id
        if category_id in (1, 2):
            serial_products.append(pid)
        elif status == "в продаже":
            bulk_products.append(pid)
        if category_id == 1:
            base = Decimal(rng.randrange(55000, 175001, 500))
        elif category_id == 2:
            base = Decimal(rng.randrange(15000, 135001, 500))
        elif category_id == 3:
            base = Decimal(rng.randrange(350, 6501, 50))
        else:
            base = Decimal(rng.randrange(700, 25001, 100))
        product_base_price[pid] = base
    ids["products"] = products

    # 3. Склады и пункты: по два объекта в каждом из трёх регионов.
    warehouses_by_region: dict[int, list[int]] = defaultdict(list)
    pickup_by_region: dict[int, list[int]] = defaultdict(list)
    warehouses: list[int] = []
    pickup_points: list[int] = []
    for i in range(6):
        region_id = i // 2 + 1
        wid = ds.add("warehouses", f"Склад {CITIES[region_id - 1]} №{cohort * 10 + i + 1:03d}",
                     region_id, 250000, "активен")
        warehouses.append(wid)
        warehouses_by_region[region_id].append(wid)
        pp_id = ds.add("pickup_points", f"Пункт самовывоза {CITIES[region_id - 1]} №{cohort * 10 + i + 1:03d}",
                       region_id, 50000, rng.choice([5, 7, 10]), "активен")
        pickup_points.append(pp_id)
        pickup_by_region[region_id].append(pp_id)
    ids["warehouses"] = warehouses
    ids["pickup_points"] = pickup_points

    # 4. Договоры и история лимитов. У каждого из 60 основных клиентов есть активный договор.
    contract_by_client: dict[int, int] = {}
    active_contracts: list[int] = []
    contract_discount: dict[int, int] = {}
    contract_delay: dict[int, int] = {}
    contract_limit_amount: dict[int, Decimal] = {}
    contract_start = date(as_of.year - 3, 1, 1)
    old_limit_start = date(as_of.year - 3, 1, 1)
    old_limit_end = date(as_of.year - 2, 12, 31)
    current_limit_start = date(as_of.year - 1, 1, 1)
    for i, client_id in enumerate(active_corporate_clients, 1):
        delay = rng.choice([15, 20, 30, 45, 60])
        discount = rng.randint(2, 12)
        contract_id = ds.add("corporate_contracts", f"CTR-{cohort + 1:03d}-{i:04d}",
                             client_id, contract_start, None, delay, discount, "действует")
        contract_by_client[client_id] = contract_id
        active_contracts.append(contract_id)
        contract_discount[contract_id] = discount
        contract_delay[contract_id] = delay
        # Последний активный договор оставляем без подтверждённых заказов: это контрольный
        # пример для проверки отказа по превышению кредитного лимита в ЛР6.
        limit = Decimal("100000.00") if i == 60 else Decimal(rng.randrange(8000000, 20000001, 100000))
        contract_limit_amount[contract_id] = limit
        ds.add("credit_limits", contract_id, old_limit_start, old_limit_end, money(limit * Decimal("0.8")), "RUB")
        ds.add("credit_limits", contract_id, current_limit_start, None, money(limit), "RUB")
    # Четыре неактивных исторических договора демонстрируют все остальные статусы.
    extra_contract_statuses = ["проект", "приостановлен", "расторгнут", "истёк"]
    for i, status in enumerate(extra_contract_statuses, 1):
        client_id = active_corporate_clients[i - 1]
        end_date = as_of - timedelta(days=30) if status in ("расторгнут", "истёк") else None
        contract_id = ds.add("corporate_contracts", f"CTR-{cohort + 1:03d}-H{i:03d}",
                             client_id, contract_start, end_date, 30, 0, status)
        ds.add("credit_limits", contract_id, old_limit_start, old_limit_end, "500000.00", "RUB")
        ds.add("credit_limits", contract_id, current_limit_start, None, "750000.00", "RUB")
    ids["corporate_contracts"] = active_contracts
    order_contracts = active_contracts[:-1]  # последний договор — контрольный, только черновики ЛР6
    credit_limit_test = {
        "contract_id": active_contracts[-1],
        "current_limit": money(contract_limit_amount[active_contracts[-1]]),
        "suggested_order_amount": "150000.00",
    }

    # 5. История региональных цен: 4 непересекающихся годовых периода.
    price_years = list(range(as_of.year - 3, as_of.year + 1))
    history_factors = [Decimal("0.79"), Decimal("0.86"), Decimal("0.93"), Decimal("1.00")]
    for pid in products:
        base = product_base_price[pid]
        for region_id in (1, 2, 3):
            regional = [Decimal("1.00"), Decimal("1.035"), Decimal("1.07")][region_id - 1]
            for year, factor in zip(price_years, history_factors):
                start = date(year, 1, 1)
                end = None if year == as_of.year else date(year, 12, 31)
                amount = (base * regional * factor).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
                ds.add("prices", pid, region_id, start, end, money(amount))

    # 6. Сценарии. Каждый сценарий делится поровну между заказами с 1 и 2 позициями.
    scenario_orders = make_scenario_orders(rng)
    one_line_scenario_counter = Counter()
    line_product_counter = {"serial": 0, "bulk": 0}
    order_specs: list[dict[str, Any]] = []
    multiwarehouse_spec: dict[str, Any] | None = None
    base_year = as_of.year
    direct_counts = Counter()

    for order_index, (scenario, line_count) in enumerate(scenario_orders, 1):
        region_id = (order_index - 1) % 3 + 1
        point_id = rng.choice(pickup_by_region[region_id])
        base_warehouse = rng.choice(warehouses_by_region[region_id])
        age_ranges = {
            "created": (0, 5), "cancelled": (3, 25), "expired_reserve": (12, 45),
            "confirmed": (1, 7), "sent": (3, 10), "partial_receipt": (3, 10),
            "ready": (2, 12), "partial_issue": (5, 25), "paid": (5, 350),
            "corporate_debt": (90, 180), "return": (35, 160), "warranty": (35, 160),
        }
        min_age, max_age = age_ranges[scenario]
        order_day = as_of - timedelta(days=rng.randint(min_age, max_age))

        if line_count == 1:
            one_line_scenario_counter[scenario] += 1
            if scenario in ("partial_receipt", "partial_issue"):
                line_types = ["bulk"]
            else:
                line_types = ["serial" if one_line_scenario_counter[scenario] <= SCENARIO_COUNTS[scenario] // 4 else "bulk"]
        else:
            line_types = ["serial", "bulk"]
            if rng.random() < 0.5:
                line_types.reverse()

        direct = scenario == "paid" and line_count == 1 and direct_counts[line_types[0]] < 20
        if direct:
            direct_counts[line_types[0]] += 1

        is_corporate = scenario == "corporate_debt" or rng.random() < 0.25
        if is_corporate:
            contract_id = rng.choice(order_contracts)
            client_id = next(cid for cid, contract in contract_by_client.items() if contract == contract_id)
            private_client_id = None
            discount = contract_discount[contract_id]
            delay = contract_delay[contract_id]
            due_date = order_day + timedelta(days=delay)
        else:
            client_id = rng.choice(active_private_clients)
            contract_id = None
            private_client_id = client_id
            discount = 0
            due_date = None

        employee_id = rng.choice(active_employees)
        status_map = {
            "created": "создан", "cancelled": "отменён", "expired_reserve": "создан",
            "confirmed": "подтверждён", "sent": "в пути", "partial_receipt": "в пути",
            "ready": "готов к выдаче", "partial_issue": "выдан частично",
            "paid": "закрыт", "corporate_debt": "закрыт", "return": "закрыт", "warranty": "закрыт",
        }
        order_created = iso_ts(order_day, rng.choice([8, 9, 10, 11, 12, 13, 14, 15, 16, 17]))
        order_id = ds.add("orders", f"ORD-{cohort + 1:03d}-{order_index:07d}",
                          order_created,
                          private_client_id, contract_id, None if direct else point_id, employee_id,
                          status_map[scenario], due_date, base_warehouse if direct else None)
        ds.add("order_status_history", order_id, order_created, "создан")
        if scenario == "cancelled":
            ds.add("order_status_history", order_id, iso_ts(order_day, 19), "отменён")
        elif scenario not in ("created", "expired_reserve"):
            ds.add("order_status_history", order_id, iso_ts(order_day, 19), "подтверждён")
            if scenario in MOVED_SCENARIOS and not direct:
                ds.add("order_status_history", order_id, iso_ts(order_day + timedelta(days=1), 10), "в пути")
                if scenario not in ("sent", "partial_receipt"):
                    ds.add("order_status_history", order_id, iso_ts(order_day + timedelta(days=2), 11), "готов к выдаче")
            if scenario in ISSUE_SCENARIOS:
                ds.add("order_status_history", order_id, iso_ts(order_day + timedelta(days=3), 14), status_map[scenario])

        line_specs: list[dict[str, Any]] = []
        for line_no, line_type in enumerate(line_types):
            if line_type == "serial":
                product_id = serial_products[line_product_counter["serial"] % len(serial_products)]
                line_product_counter["serial"] += 1
                quantity = 1
                serial = True
            else:
                product_id = bulk_products[line_product_counter["bulk"] % len(bulk_products)]
                line_product_counter["bulk"] += 1
                serial = False
                quantity = rng.choices([1, 2, 3, 4], weights=[20, 40, 28, 12])[0]
                if scenario in ("partial_receipt", "partial_issue"):
                    quantity = rng.choice([2, 3, 4])

            # Выбранный контрольный заказ резервирует одну позицию с двух складов.
            is_multi = (scenario == "ready" and line_count == 2 and multiwarehouse_spec is None and not serial)
            if is_multi:
                quantity = 4
                other_warehouse = next(w for w in warehouses_by_region[region_id] if w != base_warehouse)
                allocations = [(base_warehouse, 2), (other_warehouse, 2)]
            else:
                allocations = [(base_warehouse, quantity)]

            base_price = product_base_price[product_id]
            unit_price = price_for(base_price, region_id, order_day, base_year, discount)
            line_id = ds.add("order_lines", order_id, product_id, quantity, money(unit_price))
            line_spec = {
                "line_id": line_id,
                "product_id": product_id,
                "quantity": quantity,
                "unit_price": unit_price,
                "serial": serial,
                "allocations": allocations,
                "batch_id": None,
                "sent_items": [],
                "received_items": [],
                "issued_items": [],
            }
            line_specs.append(line_spec)
            if is_multi:
                multiwarehouse_spec = {"order_id": order_id, "region_id": region_id, "line": line_spec}

        order_specs.append({
            "order_id": order_id, "scenario": scenario, "day": order_day,
            "region_id": region_id, "point_id": point_id, "employee_id": employee_id,
            "contract_id": contract_id, "lines": line_specs, "direct": direct, "warehouse_id": base_warehouse,
        })

    # Консервативная верхняя граница долга: полная стоимость всех заказов
    # договора, даже оплаченных/отменённых. Базовые лимиты не ниже этой суммы.
    # Для ЛР6 лимиты не снижаются: стартовые данные не содержат нарушений.
    gross_by_contract = defaultdict(Decimal)
    for order in order_specs:
        if order["contract_id"] is not None:
            gross_by_contract[order["contract_id"]] += sum(l["unit_price"] * l["quantity"] for l in order["lines"])
    for i, row in enumerate(ds.rows["credit_limits"]):
        if row[1] in gross_by_contract:
            bound = gross_by_contract[row[1]] + Decimal("100000.00")
            ds.rows["credit_limits"][i] = (*row[:4], money(max(Decimal(row[4]), bound)), row[5])

    # 7. Поставки и партии. Количество каждой партии покрывает спрос на отправку
    # плюс страховой остаток; поэтому складские остатки не становятся отрицательными.
    demand: Counter[tuple[int, int]] = Counter()
    for order in order_specs:
        if order["scenario"] not in MOVED_SCENARIOS:
            continue
        for line in order["lines"]:
            for warehouse_id, qty in line["allocations"]:
                demand[(line["product_id"], warehouse_id)] += qty

    # Активные резервы занимают физический остаток, но не уменьшают его.
    # Перераспределяем страховой запас внутри одного товара при необходимости,
    # сохраняя общее количество единиц и фиксированный паспорт масштаба.
    active_needs = Counter()
    for order in order_specs:
        if order["scenario"] in ("created", "confirmed"):
            for line in order["lines"]:
                for wid, qty in line["allocations"]:
                    active_needs[(line["product_id"], wid)] += qty
    active_needs[(bulk_products[0], warehouses_by_region[1][0])] += 3  # частичная выдача ЛР6
    active_needs[(serial_products[0], warehouses[0])] += 1  # списанный экземпляр
    buffers = {(pid, wid): (10 if pid in serial_products else 50)
               for pid in products for wid in warehouses}
    for pid in products:
        for wid in warehouses:
            key = (pid, wid)
            deficit = max(0, active_needs[key] - buffers[key])
            for donor in warehouses:
                if donor == wid or deficit == 0:
                    continue
                dk = (pid, donor)
                moved = min(deficit, max(0, buffers[dk] - active_needs[dk]))
                buffers[dk] -= moved
                buffers[key] += moved
                deficit -= moved
            if deficit:
                raise RuntimeError(f"Не хватает страхового запаса для активных резервов {key}")

    batch_by_product_warehouse: dict[tuple[int, int], int] = {}
    batch_quantity: dict[tuple[int, int], int] = {}
    warehouse_stock: Counter[tuple[int, int]] = Counter()
    pickup_stock: Counter[tuple[int, int]] = Counter()
    available_items: dict[tuple[int, int], list[int]] = defaultdict(list)
    supply_by_warehouse: dict[int, int] = {}

    for warehouse_index, warehouse_id in enumerate(warehouses):
        supplier_id = active_suppliers[warehouse_index % len(active_suppliers)]
        supply_id = ds.add("supplies", f"SUP-{cohort + 1:03d}-{warehouse_index + 1:02d}",
                           supplier_id, warehouse_id, as_of - timedelta(days=365 + warehouse_index * 11), "проведена")
        supply_by_warehouse[warehouse_id] = supply_id
        for product_id in products:
            serial = product_id in serial_products
            qty = demand[(product_id, warehouse_id)] + buffers[(product_id, warehouse_id)]
            batch_id = ds.add("product_batches", product_id,
                              f"B-{cohort + 1:03d}-{warehouse_index + 1:02d}-{product_id:06d}",
                              supply_id, qty)
            batch_by_product_warehouse[(product_id, warehouse_id)] = batch_id
            batch_quantity[(product_id, warehouse_id)] = qty
            warehouse_stock[(product_id, warehouse_id)] = qty
            if serial:
                for unit_no in range(1, qty + 1):
                    item_id = len(ds.rows["product_items"]) + 1
                    scrapped = (product_id == serial_products[0] and warehouse_id == warehouses[0] and unit_no == 1)
                    if scrapped:
                        ds.add("product_items", f"SN-{cohort + 1:03d}-{warehouse_index + 1:02d}-{product_id:06d}-{unit_no:05d}",
                               batch_id, None, None, "списан")
                        warehouse_stock[(product_id, warehouse_id)] -= 1
                    else:
                        ds.add("product_items", f"SN-{cohort + 1:03d}-{warehouse_index + 1:02d}-{product_id:06d}-{unit_no:05d}",
                               batch_id, warehouse_id, None, "на хранении")
                        available_items[(product_id, warehouse_id)].append(item_id)

    # Ещё две поставки без партий демонстрируют черновик и отмену.
    ds.add("supplies", f"SUP-{cohort + 1:03d}-DRAFT", active_suppliers[0], warehouses[0], as_of, "черновик")
    ds.add("supplies", f"SUP-{cohort + 1:03d}-CANCEL", active_suppliers[1], warehouses[1], as_of - timedelta(days=2), "отменена")

    # 8. Резервы, перемещения, приёмки, выдачи, оплаты, возвраты и гарантия.
    for order in order_specs:
        for line in order["lines"]:
            first_wh = line["allocations"][0][0]
            line["batch_id"] = batch_by_product_warehouse[(line["product_id"], first_wh)]
            reserve_status = {
                "created": "активен", "cancelled": "отменён", "expired_reserve": "истёк",
                "confirmed": "активен", "sent": "отгружен", "partial_receipt": "отгружен",
                "ready": "в пункте", "partial_issue": "в пункте", "paid": "исполнен",
                "corporate_debt": "исполнен", "return": "исполнен", "warranty": "исполнен",
            }[order["scenario"]]
            for warehouse_id, qty in line["allocations"]:
                created_at = iso_ts(order["day"], 20)
                expires_day = order["day"] + timedelta(days=3 if order["scenario"] == "expired_reserve" else 7)
                if order["scenario"] == "sent":
                    expires_day = as_of + timedelta(days=2)
                reserve_id = ds.add("reserves", line["line_id"], warehouse_id, qty,
                                    created_at, iso_ts(expires_day, 9), reserve_status)
                line.setdefault("reserve_ids", []).append((reserve_id, qty))

    def update_item(item_id: int, warehouse_id: int | None, point_id: int | None, status: str) -> None:
        rows = ds.rows["product_items"]
        old = rows[item_id - 1]
        rows[item_id - 1] = (old[0], old[1], old[2], warehouse_id, point_id, status)

    # Сохраняем ID документов и количества для манифеста.
    examples: dict[str, Any] = {"multi_warehouse_transfer_ids": []}

    for order in order_specs:
        scenario = order["scenario"]
        order_id = order["order_id"]
        if scenario not in MOVED_SCENARIOS:
            if scenario == "expired_reserve":
                examples.setdefault("expired_reserve_order_id", order_id)
            if scenario == "confirmed":
                examples.setdefault("confirmed_order_id", order_id)
            if scenario == "cancelled":
                examples.setdefault("cancelled_order_id", order_id)
            continue

        if order["direct"]:
            examples.setdefault("direct_warehouse_order_id", order_id)
            continue

        groups: dict[int, list[tuple[dict[str, Any], int]]] = defaultdict(list)
        for line in order["lines"]:
            for warehouse_id, qty in line["allocations"]:
                groups[warehouse_id].append((line, qty))

        for warehouse_id, allocations in groups.items():
            transfer_status = "отправлено" if scenario == "sent" else "принято частично" if scenario == "partial_receipt" else "принято полностью"
            sent_at = iso_ts(order["day"] + timedelta(days=1), 10)
            transfer_id = ds.add("transfers", f"TR-{cohort + 1:03d}-{len(ds.rows['transfers']) + 1:07d}",
                                 warehouse_id, order["point_id"], order_id, order["employee_id"],
                                 "на пункт", sent_at, transfer_status)
            if multiwarehouse_spec and order_id == multiwarehouse_spec["order_id"]:
                examples["multi_warehouse_transfer_ids"].append(transfer_id)
            for line, qty in allocations:
                ds.add("transfer_lines", transfer_id, line["product_id"], qty)
                warehouse_stock[(line["product_id"], warehouse_id)] -= qty
                if line["serial"]:
                    items = available_items[(line["product_id"], warehouse_id)]
                    if len(items) < qty:
                        raise RuntimeError(f"Не хватает серийных экземпляров товара {line['product_id']} на складе {warehouse_id}")
                    sent_items = [items.pop(0) for _ in range(qty)]
                    line["sent_items"].extend(sent_items)
                    for item_id in sent_items:
                        ds.add("transfer_items", transfer_id, item_id)
                        update_item(item_id, None, None, "в пути")

            if scenario == "sent":
                examples.setdefault("sent_transfer_id", transfer_id)
                continue

            receipt_id = ds.add("transfer_receipts", f"RC-{cohort + 1:03d}-{len(ds.rows['transfer_receipts']) + 1:07d}",
                                transfer_id, order["employee_id"], iso_ts(order["day"] + timedelta(days=2), 11))
            for line, qty in allocations:
                received = qty
                if scenario == "partial_receipt" and not line["serial"]:
                    received = max(1, qty - 1)
                ds.add("receipt_lines", receipt_id, line["product_id"], received,
                       f"Недостача при приёмке: {qty - received} шт." if received < qty else None)
                pickup_stock[(line["product_id"], order["point_id"])] += received
                if line["serial"]:
                    for item_id in line["sent_items"]:
                        ds.add("receipt_items", receipt_id, item_id)
                        line["received_items"].append(item_id)
                        update_item(item_id, None, order["point_id"], "на хранении")
            if scenario == "partial_receipt":
                examples.setdefault("partial_receipt_order_id", order_id)
                examples.setdefault("partial_receipt_transfer_id", transfer_id)
            if scenario == "ready":
                examples.setdefault("ready_order_id", order_id)
            if scenario == "partial_issue":
                examples.setdefault("partial_issue_order_id", order_id)
            if scenario == "corporate_debt":
                examples.setdefault("corporate_debt_order_id", order_id)

    # Контрольные документы для статусов «создано» и «отменено» без движения товара.
    confirmed_order = next(o for o in order_specs if o["scenario"] == "confirmed")
    cancelled_order = next(o for o in order_specs if o["scenario"] == "cancelled")
    for order, transfer_status, suffix in [
        (confirmed_order, "создано", "DRAFT"),
        (cancelled_order, "отменено", "CANCEL"),
    ]:
        line = order["lines"][0]
        warehouse_id = line["allocations"][0][0]
        transfer_id = ds.add("transfers", f"TR-{cohort + 1:03d}-{suffix}", warehouse_id,
                             order["point_id"], order["order_id"], order["employee_id"],
                             "на пункт", None, transfer_status)
        ds.add("transfer_lines", transfer_id, line["product_id"], 1)
        examples[f"{suffix.lower()}_transfer_id"] = transfer_id

    # Выдача заказов. Частичная выдача оставляет часть несерийного количества в пункте.
    issued_amounts: dict[int, Decimal] = {}
    issue_by_order: dict[int, int] = {}
    for order in order_specs:
        scenario = order["scenario"]
        if scenario not in ISSUE_SCENARIOS:
            continue
        issue_id = ds.add("order_issues", f"ISS-{cohort + 1:03d}-{len(ds.rows['order_issues']) + 1:07d}",
                          order["order_id"], iso_ts(order["day"] + timedelta(days=3), 14), "проведён")
        issue_by_order[order["order_id"]] = issue_id
        issued_total = Decimal("0.00")
        for line in order["lines"]:
            issued_qty = line["quantity"]
            if scenario == "partial_issue" and not line["serial"]:
                issued_qty = max(1, issued_qty - 1)
            ds.add("issue_lines", issue_id, line["line_id"], issued_qty)
            # Распределяем фактическую выдачу по резервам этой позиции.
            # Если резервов несколько, сначала расходуем первый созданный резерв.
            remaining_to_allocate = issued_qty
            for reserve_id, reserved_qty in line["reserve_ids"]:
                allocated_qty = min(remaining_to_allocate, reserved_qty)
                if allocated_qty > 0:
                    ds.add("reserve_issue_allocations", issue_id, line["line_id"],
                           reserve_id, allocated_qty)
                    remaining_to_allocate -= allocated_qty
                if remaining_to_allocate == 0:
                    break
            if remaining_to_allocate > 0:
                raise RuntimeError(
                    f"Для позиции {line['line_id']} не хватает резервов на выдачу {issued_qty} шт."
                )
            issued_total += line["unit_price"] * issued_qty
            if order["direct"]:
                key = (line["product_id"], order["warehouse_id"])
                warehouse_stock[key] -= issued_qty
                if line["serial"]:
                    line["received_items"].append(available_items[key].pop(0))
            else:
                pickup_stock[(line["product_id"], order["point_id"])] -= issued_qty
            if line["serial"]:
                if len(line["received_items"]) != 1:
                    raise RuntimeError(f"Серийный товар позиции {line['line_id']} не был полностью принят до выдачи")
                item_id = line["received_items"][0]
                ds.add("issue_items", issue_id, item_id)
                line["issued_items"].append(item_id)
                update_item(item_id, None, None, "продан")
        issued_amounts[order["order_id"]] = issued_total
        if scenario == "partial_issue":
            examples.setdefault("partial_issue_issue_id", issue_id)

    # Возвраты: серийные позиции возвращаются физически, несерийные — количеством.
    serial_return_to_move: dict[str, Any] | None = None
    return_statuses_bulk = ["создан"] * 8 + ["отклонён"] * 8 + ["принят"] * 7 + ["возмещён"] * 7
    rng.shuffle(return_statuses_bulk)
    bulk_return_index = 0
    serial_return_index = 0
    for order in (o for o in order_specs if o["scenario"] == "return"):
        if len(order["lines"]) == 1:
            target_line = order["lines"][0]
        else:
            # В половине двухпозиционных заказов возвращается серийный товар,
            # в другой половине — количественный.
            serial_return_index += 1
            wanted_serial = serial_return_index % 2 == 1
            target_line = next(l for l in order["lines"] if l["serial"] == wanted_serial)
        if target_line["serial"]:
            return_status = "возмещён"
        else:
            return_status = return_statuses_bulk[bulk_return_index]
            bulk_return_index += 1
        usable = (rng.random() < 0.75)
        if target_line["serial"] and serial_return_to_move is None:
            usable = True
        returned_at = order["day"] + timedelta(days=10)
        return_id = ds.add("returns", f"RET-{cohort + 1:03d}-{len(ds.rows['returns']) + 1:06d}",
                           order["order_id"], order["employee_id"], iso_ts(returned_at, 12),
                           rng.choice(["Не подошёл размер/характеристики", "Обнаружен дефект", "Изменились потребности", "Ошибочный заказ"]),
                           return_status)
        ds.add("return_lines", return_id, target_line["line_id"], 1,
               money(target_line["unit_price"]), usable)
        if return_status in ("принят", "возмещён"):
            if target_line["serial"]:
                item_id = target_line["issued_items"][0]
                ds.add("return_items", return_id, item_id,
                       issue_by_order[order["order_id"]])
                update_item(item_id, None, order["point_id"] if usable else None, "возвращён")
                if usable:
                    pickup_stock[(target_line["product_id"], order["point_id"])] += 1
                if usable and serial_return_to_move is None:
                    serial_return_to_move = {
                        "item_id": item_id,
                        "product_id": target_line["product_id"],
                        "warehouse_id": target_line["allocations"][0][0],
                        "point_id": order["point_id"],
                        "order_id": order["order_id"],
                        "employee_id": order["employee_id"],
                        "return_id": return_id,
                    }
            elif usable:
                pickup_stock[(target_line["product_id"], order["point_id"])] += 1
        examples.setdefault("return_order_id", order["order_id"])
        examples.setdefault("return_id", return_id)

    # Одно обратное перемещение: принятый серийный возврат отправляется с пункта на склад.
    if serial_return_to_move is None:
        raise RuntimeError("Не удалось сформировать контрольный серийный возврат для обратного перемещения")
    move = serial_return_to_move
    reverse_transfer_id = ds.add("transfers", f"TR-{cohort + 1:03d}-RETURN", move["warehouse_id"],
                                 move["point_id"], move["order_id"], move["employee_id"],
                                 "на склад", iso_ts(as_of - timedelta(days=1), 10), "принято полностью")
    ds.add("transfer_lines", reverse_transfer_id, move["product_id"], 1)
    ds.add("transfer_items", reverse_transfer_id, move["item_id"])
    pickup_stock[(move["product_id"], move["point_id"])] -= 1
    warehouse_stock[(move["product_id"], move["warehouse_id"])] += 1
    update_item(move["item_id"], None, None, "в пути")
    reverse_receipt_id = ds.add("transfer_receipts", f"RC-{cohort + 1:03d}-RETURN", reverse_transfer_id,
                                move["employee_id"], iso_ts(as_of, 10))
    ds.add("receipt_lines", reverse_receipt_id, move["product_id"], 1, None)
    ds.add("receipt_items", reverse_receipt_id, move["item_id"])
    update_item(move["item_id"], move["warehouse_id"], None, "на хранении")
    examples["reverse_transfer_id"] = reverse_transfer_id

    # Гарантийные обращения: 30 по серийным экземплярам и 30 по партиям.
    warranty_statuses = ["принято", "диагностика", "ремонт", "замена", "отказ", "закрыто"] * 10
    rng.shuffle(warranty_statuses)
    serial_warranty_counter = 0
    for order in (o for o in order_specs if o["scenario"] == "warranty"):
        if len(order["lines"]) == 1:
            target_line = order["lines"][0]
        else:
            serial_warranty_counter += 1
            wanted_serial = serial_warranty_counter % 2 == 1
            target_line = next(l for l in order["lines"] if l["serial"] == wanted_serial)
        claim_status = warranty_statuses[len(ds.rows["warranty_claims"]) % len(warranty_statuses)]
        item_id = target_line["issued_items"][0] if target_line["serial"] else None
        batch_id = None if target_line["serial"] else target_line["batch_id"]
        claim_day = order["day"] + timedelta(days=20)
        claim_id = ds.add("warranty_claims", f"WAR-{cohort + 1:03d}-{len(ds.rows['warranty_claims']) + 1:06d}",
                          target_line["line_id"], item_id, batch_id, iso_ts(claim_day, 13),
                          rng.choice(["Не включается", "Самопроизвольное отключение", "Перегрев", "Не определяется системой", "Повреждение разъёма"]),
                          claim_status)
        if item_id is not None and claim_status in ("принято", "диагностика", "ремонт", "замена"):
            update_item(item_id, None, None, "в сервисе")
        examples.setdefault("warranty_order_id", order["order_id"])
        examples.setdefault("warranty_claim_id", claim_id)

    # Оплаты: полная, частичная корпоративная и оплата фактически выданной части.
    for order in order_specs:
        scenario = order["scenario"]
        if scenario not in ISSUE_SCENARIOS:
            continue
        total = sum((l["unit_price"] * l["quantity"] for l in order["lines"]), Decimal("0.00"))
        if scenario == "corporate_debt":
            amount = (total * Decimal("0.25")).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
        elif scenario == "partial_issue":
            amount = issued_amounts[order["order_id"]]
        else:
            amount = total
        ds.add("payments", f"PAY-{cohort + 1:03d}-{len(ds.rows['payments']) + 1:07d}",
               order["order_id"], iso_ts(order["day"] + timedelta(days=3), 15), money(amount), "проведён")
    # Аннулированная оплата и аннулированная выдача — контроль статуса posting_status.
    ds.add("payments", f"PAY-{cohort + 1:03d}-VOID", cancelled_order["order_id"],
           iso_ts(cancelled_order["day"], 12), "0.00", "аннулирован")
    ds.add("order_issues", f"ISS-{cohort + 1:03d}-VOID", cancelled_order["order_id"],
           iso_ts(cancelled_order["day"], 13), "аннулирован")

    # Контрольные сценарии ЛР6. Не расходуем RNG, чтобы сохранить старые данные.
    # Частичная выдача со склада: 3 зарезервировано, 1 выдано, 2 подлежат освобождению.
    test_day = as_of - timedelta(days=10)
    test_wh = warehouses_by_region[1][0]
    test_product = bulk_products[0]
    test_price = price_for(product_base_price[test_product], 1, test_day, base_year, 0)
    test_employee = active_employees[0]
    test_order = ds.add("orders", f"ORD-{cohort + 1:03d}-LAB6-RESERVE",
                        iso_ts(test_day, 8), active_private_clients[0], None, None,
                        test_employee, "выдан частично", None, test_wh)
    ds.add("order_status_history", test_order, iso_ts(test_day, 8), "создан")
    ds.add("order_status_history", test_order, iso_ts(test_day, 9), "подтверждён")
    ds.add("order_status_history", test_order, iso_ts(test_day + timedelta(days=3), 14), "выдан частично")
    test_line = ds.add("order_lines", test_order, test_product, 3, money(test_price))
    test_reserve = ds.add("reserves", test_line, test_wh, 3, iso_ts(test_day, 9),
                          iso_ts(test_day + timedelta(days=7), 9), "активен")
    test_issue = ds.add("order_issues", f"ISS-{cohort + 1:03d}-LAB6-RESERVE", test_order,
                        iso_ts(test_day + timedelta(days=3), 14), "проведён")
    ds.add("issue_lines", test_issue, test_line, 1)
    ds.add("reserve_issue_allocations", test_issue, test_line, test_reserve, 1)
    ds.add("payments", f"PAY-{cohort + 1:03d}-LAB6-RESERVE", test_order,
           iso_ts(test_day + timedelta(days=3), 15), money(test_price), "проведён")
    warehouse_stock[(test_product, test_wh)] -= 1
    examples["lab6_partial_reserve"] = {"order_id": test_order, "order_line_id": test_line,
        "reserve_id": test_reserve, "issue_id": test_issue, "warehouse_id": test_wh,
        "product_id": test_product, "reserved_quantity": 3, "issued_quantity": 1,
        "expected_release": 2, "control_at": iso_ts(as_of, 23)}

    # Контрольный договор: четыре черновика, ни один пока не занимает лимит.
    # Два заказа по отдельности помещаются в лимит, вместе — нет;
    # ещё один превышает его сам по себе, последний полностью предоплачен.
    cid = active_contracts[-1]
    cp = max(bulk_products, key=lambda prod: product_base_price[prod])
    cd = as_of - timedelta(days=1)
    unit = price_for(product_base_price[cp], 1, cd, base_year, contract_discount[cid])
    low_qty = int((Decimal("55000") + unit - Decimal("0.01")) // unit)
    high_qty = int(Decimal("100000") // unit) + 1
    credit_limit_test["draft_orders"] = []
    for suffix, quantity, prepaid in (("A", low_qty, False), ("B", low_qty, False),
                                     ("OVER", high_qty, False), ("PAID", high_qty, True)):
        oid = ds.add("orders", f"ORD-{cohort + 1:03d}-LAB6-{suffix}",
                     iso_ts(cd, 8), None, cid, pickup_by_region[1][0], test_employee,
                     "создан", cd + timedelta(days=contract_delay[cid]), None)
        ds.add("order_status_history", oid, iso_ts(cd, 8), "создан")
        ds.add("order_lines", oid, cp, quantity, money(unit))
        amount = unit * quantity
        if prepaid:
            ds.add("payments", f"PAY-{cohort + 1:03d}-LAB6-{suffix}", oid,
                   iso_ts(cd, 9), money(amount), "проведён")
        credit_limit_test["draft_orders"].append({"case": suffix, "order_id": oid,
            "total": money(amount), "paid": money(amount if prepaid else 0)})

    # Удобные ID для последующего тестирования возвратов и приёмок.
    # Берём существующие документы, не создавая ошибочных возвратов в базе.
    return_order = next(o for o in order_specs if o["scenario"] == "paid"
                        and len(o["lines"]) == 2
                        and any(not l["serial"] and l["quantity"] >= 2 for l in o["lines"]))
    serial_line = next(l for l in return_order["lines"] if l["serial"])
    bulk_line = next(l for l in return_order["lines"] if not l["serial"])
    issue_id = issue_by_order[return_order["order_id"]]
    right_item = serial_line["issued_items"][0]
    wrong_item = next(item for iid, item in ds.rows["issue_items"]
                      if iid != issue_id and item != right_item
                      and ds.rows["product_batches"][ds.rows["product_items"][item - 1][2] - 1][1]
                          == serial_line["product_id"])
    examples["lab6_return_test"] = {"order_id": return_order["order_id"],
        "issue_id": issue_id, "serial_order_line_id": serial_line["line_id"],
        "correct_item_id": right_item, "wrong_item_id_same_product": wrong_item,
        "bulk_order_line_id": bulk_line["line_id"], "bulk_issued_quantity": bulk_line["quantity"]}
    sent_ids = {t[0] for t in ds.rows["transfers"] if t[8] == "отправлено" and
                t[2] in warehouses and t[6] == "на пункт"}
    sent_lines = defaultdict(list)
    for tid, pid, qty in ds.rows["transfer_lines"]:
        if tid in sent_ids:
            sent_lines[tid].append({"product_id": pid, "remaining_quantity": qty})
    receipt_test_id = next(tid for tid, lines in sent_lines.items()
                           if len(lines) >= 2 and any(l["product_id"] in serial_products for l in lines))
    examples["lab6_receipt_test"] = {"transfer_id": receipt_test_id,
        "employee_id": ds.rows["transfers"][receipt_test_id - 1][5],
        "pickup_point_id": ds.rows["transfers"][receipt_test_id - 1][3],
        "lines": sent_lines[receipt_test_id],
        "item_ids": [item for tid, item in ds.rows["transfer_items"] if tid == receipt_test_id]}

    control_at = iso_ts(as_of, 23)
    local_issued = Counter()
    for iid, lid, rid, qty in ds.rows["reserve_issue_allocations"]:
        if ds.rows["order_issues"][iid - 1][4] == "проведён":
            local_issued[rid] += qty
    expired = [r for r in ds.rows["reserves"] if r[2] in warehouses
               and r[6] == "активен" and r[5] <= control_at and r[3] > local_issued[r[0]]]
    examples["lab6_expired_reserve_test"] = {"control_at": control_at,
        "expected_closed": len(expired),
        "expected_released": sum(r[3] - local_issued[r[0]] for r in expired)}

    # 9. Снимки остатков по всем сочетаниям товар/склад и товар/пункт.
    for product_id in products:
        for warehouse_id in warehouses:
            ds.add("warehouse_stock", product_id, warehouse_id,
                   warehouse_stock[(product_id, warehouse_id)])
        for point_id in pickup_points:
            ds.add("pickup_point_stock", product_id, point_id,
                   pickup_stock[(product_id, point_id)])

    # Контрольные ID и статистика для scenario_manifest.json.
    examples["multi_warehouse_order_id"] = multiwarehouse_spec["order_id"] if multiwarehouse_spec else None
    examples["multi_warehouse_order_line_id"] = multiwarehouse_spec["line"]["line_id"] if multiwarehouse_spec else None
    examples["multi_warehouse_reserve_count"] = 2 if multiwarehouse_spec else 0
    examples["corporate_debt_order_id"] = examples.get("corporate_debt_order_id")
    examples["expired_reserve_order_id"] = examples.get("expired_reserve_order_id")
    examples["partial_receipt_order_id"] = examples.get("partial_receipt_order_id")
    examples["partial_issue_order_id"] = examples.get("partial_issue_order_id")
    examples["return_order_id"] = examples.get("return_order_id")
    examples["warranty_order_id"] = examples.get("warranty_order_id")
    examples["credit_limit_test"] = credit_limit_test

    return {
        "cohort": cohort + 1,
        "examples": examples,
        "scenario_counts": dict(SCENARIO_COUNTS),
        "lab6_fixture_counts": {"credit_draft_orders": 4, "partially_issued_warehouse_orders": 1},
        "ids": {k: v for k, v in ids.items()},
    }


def generate_dataset(scale: int, seed: int, as_of: date) -> tuple[Dataset, list[dict[str, Any]]]:
    ds = Dataset()
    manifests = []
    for cohort in range(scale):
        cohort_seed = seed + cohort * 1_000_003
        manifests.append(generate_cohort(ds, cohort, cohort_seed, as_of))
    return ds, manifests


def debt_by_contract(ds: Dataset, as_of: date) -> dict[int, Decimal]:
    """Занятый лимит по правилам запроса №3 на конец отчётного дня (UTC)."""
    cutoff = iso_ts(as_of + timedelta(days=1), 0)
    latest = {}
    for order_id, changed_at, status in ds.rows["order_status_history"]:
        if changed_at < cutoff and (order_id not in latest or changed_at > latest[order_id][0]):
            latest[order_id] = (changed_at, status)
    accepted_statuses = {"подтверждён", "в пути", "готов к выдаче", "выдан частично", "закрыт"}
    contracts = {r[0]: r for r in ds.rows["corporate_contracts"]
                 if r[7] == "действует" and r[3] <= as_of and (r[4] is None or r[4] >= as_of)}
    eligible = {r[0]: r[4] for r in ds.rows["orders"]
                if r[4] in contracts and r[2] < cutoff
                and r[2][:10] >= contracts[r[4]][3].isoformat()
                and r[0] in latest and latest[r[0]][1] in accepted_statuses}
    totals = defaultdict(Decimal)
    paid = defaultdict(Decimal)
    for row in ds.rows["order_lines"]:
        if row[1] in eligible:
            totals[row[1]] += Decimal(row[4]) * row[3]
    for row in ds.rows["payments"]:
        if row[2] in eligible and row[3] < cutoff and row[5] == "проведён":
            paid[row[2]] += Decimal(row[4])
    debt = defaultdict(Decimal)
    for order_id, contract_id in eligible.items():
        debt[contract_id] += max(Decimal(0), totals[order_id] - paid[order_id])
    return debt


def expected_counts(scale: int) -> dict[str, int]:
    result = dict(FIXED_COUNTS)
    result.update({table: count * scale for table, count in DEFAULT_ROWS_PER_SCALE.items()})
    return result


def validate_dataset(ds: Dataset, manifests: list[dict[str, Any]], as_of: date) -> None:
    """Быстрая проверка ссылок и основных бизнес-инвариантов до записи SQL."""
    pk = {table: {row[0] for row in rows} for table, rows in ds.rows.items() if table in IDENTITY_TABLES}
    pk["product_categories"] = {1, 2, 3, 4}
    pk["regions"] = {1, 2, 3}
    fk_rules = {
        "products": {3: "product_categories"},
        "warehouses": {2: "regions"},
        "pickup_points": {2: "regions"},
        "supplies": {2: "suppliers", 3: "warehouses"},
        "product_batches": {1: "products", 3: "supplies"},
        "product_items": {2: "product_batches", 3: "warehouses", 4: "pickup_points"},
        "prices": {1: "products", 2: "regions"},
        "corporate_contracts": {2: "corporate_clients"},
        "credit_limits": {1: "corporate_contracts"},
        "orders": {3: "private_clients", 4: "corporate_contracts", 5: "pickup_points", 6: "employees", 9: "warehouses"},
        "order_status_history": {0: "orders"},
        "order_lines": {1: "orders", 2: "products"},
        "reserves": {1: "order_lines", 2: "warehouses"},
        "transfers": {2: "warehouses", 3: "pickup_points", 4: "orders", 5: "employees"},
        "transfer_receipts": {2: "transfers", 3: "employees"},
        "returns": {2: "orders", 3: "employees"},
        "warranty_claims": {2: "order_lines", 3: "product_items", 4: "product_batches"},
        "order_issues": {2: "orders"},
        "payments": {2: "orders"},
        "warehouse_stock": {0: "products", 1: "warehouses"},
        "pickup_point_stock": {0: "products", 1: "pickup_points"},
        "transfer_lines": {0: "transfers", 1: "products"},
        "transfer_items": {0: "transfers", 1: "product_items"},
        "receipt_lines": {0: "transfer_receipts", 1: "products"},
        "receipt_items": {0: "transfer_receipts", 1: "product_items"},
        "issue_lines": {0: "order_issues", 1: "order_lines"},
        "issue_items": {0: "order_issues", 1: "product_items"},
        "return_lines": {0: "returns", 1: "order_lines"},
        "return_items": {0: "returns", 1: "product_items", 2: "order_issues"},
        "reserve_issue_allocations": {0: "order_issues", 1: "order_lines", 2: "reserves"},
    }
    for table, rules in fk_rules.items():
        for row_no, row in enumerate(ds.rows[table], 1):
            for column_no, parent in rules.items():
                value = row[column_no]
                if value is not None and value not in pk[parent]:
                    raise RuntimeError(f"Нарушен FK: {table}, строка {row_no}, ссылка на {parent}={value}")

    # Уникальные ключи, включая составные PK ассоциативных таблиц.
    unique_rules = {
        "suppliers": [(2,)], "corporate_clients": [(2,)], "private_clients": [(2,)],
        "employees": [(1,)], "products": [(1,)], "warehouses": [(1,)],
        "pickup_points": [(1,)], "supplies": [(1,)], "product_batches": [(1, 2)],
        "product_items": [(1,)], "prices": [(1, 2, 3)], "corporate_contracts": [(1,)],
        "credit_limits": [(1, 2)], "orders": [(1,)], "order_status_history": [(0, 1)], "order_lines": [(1, 2)],
        "transfers": [(1,)], "transfer_receipts": [(1,)], "returns": [(1,)],
        "warranty_claims": [(1,)], "order_issues": [(1,)], "payments": [(1,)],
        "warehouse_stock": [(0, 1)], "pickup_point_stock": [(0, 1)],
        "transfer_lines": [(0, 1)], "transfer_items": [(0, 1)],
        "receipt_lines": [(0, 1)], "receipt_items": [(0, 1)],
        "issue_lines": [(0, 1)], "issue_items": [(0, 1)],
        "return_lines": [(0, 1)], "return_items": [(0, 1)],
        "reserve_issue_allocations": [(0, 1, 2)],
    }
    for table, keys in unique_rules.items():
        for indexes in keys:
            values = [tuple(row[i] for i in indexes) for row in ds.rows[table]]
            if len(values) != len(set(values)):
                raise RuntimeError(f"Нарушена уникальность {table}{indexes}")

    # Один клиент в заказе; один активный договор на клиента.
    for row in ds.rows["orders"]:
        if (row[3] is None) == (row[4] is None):
            raise RuntimeError(f"Заказ {row[0]} должен иметь ровно одного заказчика")
        if (row[5] is None) == (row[9] is None):
            raise RuntimeError(f"Заказ {row[0]} должен иметь ровно одно место выдачи")
    histories = defaultdict(list)
    for row in ds.rows["order_status_history"]:
        histories[row[0]].append(row)
    gross_by_contract = defaultdict(Decimal)
    order_docs = {row[0]: row for row in ds.rows["orders"]}
    for row in ds.rows["orders"]:
        events = sorted(histories[row[0]], key=lambda e: e[1])
        if not events or events[0][1:] != (row[2], "создан") or events[-1][2] != row[7]:
            raise RuntimeError(f"Неверная история заказа {row[0]}")
    for line in ds.rows["order_lines"]:
        contract = order_docs[line[1]][4]
        if contract is not None:
            gross_by_contract[contract] += Decimal(line[4]) * line[3]
    # ЛР6: превышений в начальных данных нет. Черновики не занимают лимит.
    actual_debt = debt_by_contract(ds, as_of)
    test_contracts = {m["examples"]["credit_limit_test"]["contract_id"] for m in manifests}
    if any(actual_debt[c] != 0 for c in test_contracts):
        raise RuntimeError("Контрольный договор не должен иметь подтверждённой задолженности")
    for m in manifests:
        cases6 = m["examples"]["credit_limit_test"]["draft_orders"]
        amounts = {c["case"]: Decimal(c["total"]) for c in cases6}
        if not (0 < amounts["A"] <= 100000 and 0 < amounts["B"] <= 100000
                and amounts["A"] + amounts["B"] > 100000 and amounts["OVER"] > 100000
                and amounts["PAID"] == Decimal(cases6[-1]["paid"]) > 100000):
            raise RuntimeError("Неверные контрольные заказы для триггера лимита")
        if any(order_docs[c["order_id"]][7] != "создан" for c in cases6):
            raise RuntimeError("Контрольные заказы должны оставаться черновиками")
    limits_by_contract = defaultdict(list)
    for row in ds.rows["credit_limits"]:
        if row[5] != "RUB":
            raise RuntimeError(f"Неверная валюта лимита {row[0]}")
        limits_by_contract[row[1]].append(row)
        # Консервативная гарантия для обычных договоров, включая историю лимитов.
        if row[1] not in test_contracts and Decimal(row[4]) < gross_by_contract[row[1]]:
            raise RuntimeError(f"Лимит {row[0]} ниже полной стоимости заказов")
        if row[2] <= as_of and (row[3] is None or row[3] >= as_of):
            if actual_debt[row[1]] > Decimal(row[4]):
                raise RuntimeError(f"Превышение лимита {row[0]} на отчётную дату")

    # Дополнительно проверяем правила будущего триггера: долги по всем договорам
    # одного клиента и лимит договора, действующий на дату конкретного заказа.
    contract_clients = {r[0]: r[2] for r in ds.rows["corporate_contracts"]}
    accepted = {"подтверждён", "в пути", "готов к выдаче", "выдан частично", "закрыт"}
    totals = defaultdict(Decimal)
    paid = defaultdict(Decimal)
    for line in ds.rows["order_lines"]:
        totals[line[1]] += Decimal(line[4]) * line[3]
    for pay in ds.rows["payments"]:
        if pay[5] == "проведён":
            paid[pay[2]] += Decimal(pay[4])
    debt_by_client = defaultdict(Decimal)
    unpaid = []
    for o in ds.rows["orders"]:
        if o[4] is None or o[7] not in accepted:
            continue
        balance = max(Decimal(0), totals[o[0]] - paid[o[0]])
        if balance > 0:
            debt_by_client[contract_clients[o[4]]] += balance
            unpaid.append(o)
    for o in unpaid:
        order_date = date.fromisoformat(o[2][:10])
        valid = [r for r in limits_by_contract[o[4]]
                 if r[2] <= order_date and (r[3] is None or r[3] >= order_date)]
        if len(valid) != 1:
            raise RuntimeError(f"Для заказа {o[0]} отсутствует единственный действующий лимит")
        if debt_by_client[contract_clients[o[4]]] > Decimal(valid[0][4]):
            raise RuntimeError(f"Превышение лимита по заказу {o[0]}")
    print("Кредитные лимиты: превышений 0; запрос №3 должен вернуть 0 строк на отчётную дату.")
    active_contract_clients = [row[2] for row in ds.rows["corporate_contracts"] if row[7] == "действует"]
    if len(active_contract_clients) != len(set(active_contract_clients)):
        raise RuntimeError("У корпоративного клиента найдено несколько действующих договоров")

    products = {row[0]: row for row in ds.rows["products"]}
    items_per_batch = Counter(row[2] for row in ds.rows["product_items"])
    for batch in ds.rows["product_batches"]:
        serialized = products[batch[1]][3] in (1, 2)
        expected = batch[4] if serialized else 0
        if items_per_batch[batch[0]] != expected:
            raise RuntimeError(f"Партия {batch[0]}: ожидается {expected} экземпляров, создано {items_per_batch[batch[0]]}")

    order_lines = {row[0]: row for row in ds.rows["order_lines"]}
    reserved = Counter()
    for row in ds.rows["reserves"]:
        reserved[row[1]] += row[3]
    for line_id, quantity in reserved.items():
        if quantity > order_lines[line_id][3]:
            raise RuntimeError(f"Резерв по позиции {line_id} превышает заказанное количество")

    issued = Counter()
    issue_docs = {row[0]: row for row in ds.rows["order_issues"]}
    for row in ds.rows["issue_lines"]:
        issue = issue_docs[row[0]]
        if issue[4] == "проведён":
            issued[row[1]] += row[2]
    for line_id, quantity in issued.items():
        if quantity > order_lines[line_id][3]:
            raise RuntimeError(f"Выдача по позиции {line_id} превышает заказанное количество")

    # Точное соответствие выдач резервам, серийных экземпляров — строкам документов.
    reserve_docs = {r[0]: r for r in ds.rows["reserves"]}
    issue_line_docs = {(r[0], r[1]): r[2] for r in ds.rows["issue_lines"]}
    allocation_by_issue = Counter()
    consumed = Counter()
    for iid, lid, rid, qty in ds.rows["reserve_issue_allocations"]:
        if (iid, lid) not in issue_line_docs or reserve_docs[rid][1] != lid or qty <= 0:
            raise RuntimeError("Некорректная связь выдачи с резервом")
        allocation_by_issue[(iid, lid)] += qty
        if issue_docs[iid][4] == "проведён":
            consumed[rid] += qty
    if dict(allocation_by_issue) != issue_line_docs:
        raise RuntimeError("Количество выдачи не совпадает с распределением по резервам")
    if any(consumed[rid] > row[3] for rid, row in reserve_docs.items()):
        raise RuntimeError("Выдано больше, чем зарезервировано")
    active_reserved = Counter()
    for rid, row in reserve_docs.items():
        if row[6] == "активен":
            active_reserved[(order_lines[row[1]][2], row[2])] += row[3] - consumed[rid]
    physical = {(r[0], r[1]): r[2] for r in ds.rows["warehouse_stock"]}
    if any(qty > physical.get(key, 0) for key, qty in active_reserved.items()):
        raise RuntimeError("Активные резервы превышают физический остаток")
    item_product = {r[0]: ds.rows["product_batches"][r[2] - 1][1] for r in ds.rows["product_items"]}
    order_line_by_order_product = {
        (r[1], r[2]): r[0] for r in ds.rows["order_lines"]
    }
    issued_items = {(iid, item) for iid, item in ds.rows["issue_items"]}
    item_counts = Counter()
    for iid, item in issued_items:
        issue_order_id = issue_docs[iid][2]
        line_id = order_line_by_order_product.get((issue_order_id, item_product[item]))
        if line_id is None or (iid, line_id) not in issue_line_docs:
            raise RuntimeError("Экземпляр не соответствует позиции документа выдачи")
        item_counts[(iid, line_id)] += 1
    for key, qty in issue_line_docs.items():
        serial = products[order_lines[key[1]][2]][3] in (1, 2)
        if item_counts[key] != (qty if serial else 0):
            raise RuntimeError("Неверное количество серийных экземпляров в выдаче")
    return_line_docs = {(r[0], r[1]): r[2] for r in ds.rows["return_lines"]}
    return_item_counts = Counter()
    seen_returned = set()
    return_headers = {r[0]: r for r in ds.rows["returns"]}
    for rid, item, iid in ds.rows["return_items"]:
        return_order_id = return_headers[rid][2]
        line_id = order_line_by_order_product.get((return_order_id, item_product[item]))
        if line_id is None or (rid, line_id) not in return_line_docs \
                or (iid, item) not in issued_items \
                or issue_docs[iid][4] != "проведён" \
                or issue_docs[iid][2] != return_order_id:
            raise RuntimeError("Возвращаемый экземпляр отсутствует в выдаче этого заказа или позиции")
        if return_headers[rid][6] != "отклонён":
            if (iid, item) in seen_returned:
                raise RuntimeError("Экземпляр возвращён повторно")
            seen_returned.add((iid, item))
        return_item_counts[(rid, line_id)] += 1
    for key, qty in return_line_docs.items():
        serial = products[order_lines[key[1]][2]][3] in (1, 2)
        if return_item_counts[key] != (qty if serial else 0):
            raise RuntimeError("Неверное количество серийных экземпляров в возврате")

    returned = Counter()
    returns = {row[0]: row for row in ds.rows["returns"]}
    for row in ds.rows["return_lines"]:
        if returns[row[0]][6] in ("принят", "возмещён"):
            returned[row[1]] += row[2]
    for line_id, quantity in returned.items():
        if quantity > issued[line_id]:
            raise RuntimeError(f"Возврат по позиции {line_id} превышает выданное количество")

    if any(row[2] < 0 for row in ds.rows["warehouse_stock"] + ds.rows["pickup_point_stock"]):
        raise RuntimeError("Сгенерирован отрицательный складской остаток")

    # Баланс складов и пунктов проверяется ещё до передачи SQL в psql.
    supply_docs = {row[0]: row for row in ds.rows["supplies"]}
    batch_docs = {row[0]: row for row in ds.rows["product_batches"]}
    transfer_docs = {row[0]: row for row in ds.rows["transfers"]}
    receipt_docs = {row[0]: row for row in ds.rows["transfer_receipts"]}
    supplied = Counter()
    outbound = Counter()
    inbound_warehouse = Counter()
    scrapped = Counter()
    for batch in ds.rows["product_batches"]:
        supply = supply_docs[batch[3]]
        supplied[(batch[1], supply[3])] += batch[4]
    for line in ds.rows["transfer_lines"]:
        transfer = transfer_docs[line[0]]
        if transfer[7] is not None and transfer[6] == "на пункт":
            outbound[(line[1], transfer[2])] += line[2]
    for line in ds.rows["receipt_lines"]:
        receipt = receipt_docs[line[0]]
        transfer = transfer_docs[receipt[2]]
        if transfer[6] == "на склад":
            inbound_warehouse[(line[1], transfer[2])] += line[2]
    for item in ds.rows["product_items"]:
        if item[5] == "списан":
            batch = batch_docs[item[2]]
            supply = supply_docs[batch[3]]
            scrapped[(batch[1], supply[3])] += 1
    issued_warehouse = Counter()
    returned_warehouse = Counter()
    order_docs = {row[0]: row for row in ds.rows["orders"]}
    for line in ds.rows["issue_lines"]:
        issue = issue_docs[line[0]]
        order_line = order_lines[line[1]]
        order = order_docs[order_line[1]]
        if issue[4] == "проведён" and order[9] is not None:
            issued_warehouse[(order_line[2], order[9])] += line[2]
    for line in ds.rows["return_lines"]:
        ret = returns[line[0]]
        order_line = order_lines[line[1]]
        order = order_docs[order_line[1]]
        if line[4] and ret[6] in ("принят", "возмещён") and order[9] is not None:
            returned_warehouse[(order_line[2], order[9])] += line[2]
    warehouse_actual = {(row[0], row[1]): row[2] for row in ds.rows["warehouse_stock"]}
    for key, received_qty in supplied.items():
        expected = received_qty - outbound[key] + inbound_warehouse[key] - scrapped[key] - issued_warehouse[key] + returned_warehouse[key]
        if warehouse_actual.get(key) != expected:
            raise RuntimeError(f"Неверный остаток склада для товар/склад {key}: ожидалось {expected}, получено {warehouse_actual.get(key)}")

    received_point = Counter()
    issued_point = Counter()
    usable_returns = Counter()
    sent_back = Counter()
    order_docs = {row[0]: row for row in ds.rows["orders"]}
    order_line_docs = {row[0]: row for row in ds.rows["order_lines"]}
    issue_docs = {row[0]: row for row in ds.rows["order_issues"]}
    return_docs = {row[0]: row for row in ds.rows["returns"]}
    for line in ds.rows["receipt_lines"]:
        receipt = receipt_docs[line[0]]
        transfer = transfer_docs[receipt[2]]
        key = (line[1], transfer[3])
        if transfer[6] == "на пункт":
            received_point[key] += line[2]
        else:
            sent_back[key] += line[2]
    for line in ds.rows["issue_lines"]:
        issue = issue_docs[line[0]]
        if issue[4] == "проведён":
            order_line = order_line_docs[line[1]]
            order = order_docs[order_line[1]]
            issued_point[(order_line[2], order[5])] += line[2]
    for line in ds.rows["return_lines"]:
        ret = return_docs[line[0]]
        if line[4] and ret[6] in ("принят", "возмещён"):
            order_line = order_line_docs[line[1]]
            order = order_docs[order_line[1]]
            usable_returns[(order_line[2], order[5])] += line[2]
    pickup_actual = {(row[0], row[1]): row[2] for row in ds.rows["pickup_point_stock"]}
    for key, actual in pickup_actual.items():
        expected = received_point[key] - issued_point[key] + usable_returns[key] - sent_back[key]
        if actual != expected:
            raise RuntimeError(f"Неверный остаток пункта для товар/пункт {key}: ожидалось {expected}, получено {actual}")

    # Для серийных категорий остаток в таблице должен совпадать с числом экземпляров по месту.
    product_docs = {row[0]: row for row in ds.rows["products"]}
    item_warehouse = Counter()
    item_point = Counter()
    for item in ds.rows["product_items"]:
        batch = batch_docs[item[2]]
        product_id = batch[1]
        if item[3] is not None and item[5] == "на хранении":
            item_warehouse[(product_id, item[3])] += 1
        if item[4] is not None and item[5] in ("на хранении", "возвращён"):
            item_point[(product_id, item[4])] += 1
    for row in ds.rows["warehouse_stock"]:
        product_id, warehouse_id, qty = row
        if product_docs[product_id][3] in (1, 2) and item_warehouse[(product_id, warehouse_id)] != qty:
            raise RuntimeError(f"Серийный остаток на складе не совпадает с экземплярами: {(product_id, warehouse_id)}")
    for row in ds.rows["pickup_point_stock"]:
        product_id, point_id, qty = row
        if product_docs[product_id][3] in (1, 2) and item_point[(product_id, point_id)] != qty:
            raise RuntimeError(f"Серийный остаток в пункте не совпадает с экземплярами: {(product_id, point_id)}")


def validate_counts(ds: Dataset, scale: int) -> None:
    expected = expected_counts(scale)
    for table, want in DEFAULT_ROWS_PER_SCALE.items():
        got = len(ds.rows[table])
        if got != want * scale:
            raise RuntimeError(f"Таблица {table}: ожидалось {want * scale}, сгенерировано {got}")
    if len(ds.rows) != len(TABLE_COLUMNS):
        raise RuntimeError("Внутренняя ошибка: число таблиц генератора не равно 34 операционным таблицам")
    print("Количество строк, которое будет загружено:")
    for table in [*FIXED_COUNTS, *DEFAULT_ROWS_PER_SCALE]:
        print(f"  {table:<22} {expected[table]:>10,}")
    print(f"  {'ИТОГО':<22} {sum(expected.values()):>10,}")


def write_copy_sql(path: Path, ds: Dataset, scale: int, seed: int, as_of: date) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    counts = expected_counts(scale)
    with path.open("w", encoding="utf-8", newline="") as out:
        out.write(f"-- Citylinkory synthetic data; scale={scale}; seed={seed}; as_of={as_of.isoformat()}\n")
        out.write("BEGIN;\nSET LOCAL search_path TO citylinkory, public;\n")
        out.write("DO $$ BEGIN IF EXISTS (SELECT 1 FROM citylinkory.orders) OR EXISTS (SELECT 1 FROM citylinkory.supplies) THEN RAISE EXCEPTION 'Операционные данные уже существуют: используйте rebuild.sh --reset'; END IF; END $$;\n")
        for table, columns in TABLE_COLUMNS.items():
            out.write(f"COPY citylinkory.{table} ({', '.join(columns)}) FROM STDIN WITH (FORMAT csv, NULL '\\N');\n")
            writer = csv.writer(out, lineterminator="\n", quoting=csv.QUOTE_MINIMAL)
            for row in ds.rows[table]:
                writer.writerow([r"\N" if value is None else str(value) for value in row])
            out.write("\\.\n")
            if table in IDENTITY_TABLES and ds.rows[table]:
                pk = columns[0]
                out.write(f"SELECT setval(pg_get_serial_sequence('citylinkory.{table}', '{pk}'), (SELECT max({pk}) FROM citylinkory.{table}));\n")
        out.write("DO $$ DECLARE v_table text; v_expected bigint; v_actual bigint; BEGIN\n")
        out.write("  FOR v_table, v_expected IN SELECT * FROM (VALUES\n")
        all_counts = list(counts.items())
        for i, (table, want) in enumerate(all_counts):
            out.write(f"    ('{table}', {want})" + ("," if i < len(all_counts) - 1 else "") + "\n")
        out.write("  ) AS expected(table_name, expected_rows) LOOP\n")
        out.write("    EXECUTE format('SELECT count(*) FROM citylinkory.%I', v_table) INTO v_actual;\n")
        out.write("    IF v_actual <> v_expected THEN RAISE EXCEPTION 'Таблица %: ожидалось % строк, получено %', v_table, v_expected, v_actual; END IF;\n")
        out.write("  END LOOP;\n")
        out.write(f"  RAISE NOTICE 'Проверено количество строк во всех 36 таблицах: scale={scale}';\nEND $$;\nCOMMIT;\n")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("-m", "--scale", type=int, default=DEFAULT_SCALE,
                        help="количество независимых наборов магазина (по умолчанию 1)")
    parser.add_argument("--seed", type=int, default=DEFAULT_SEED,
                        help="seed для воспроизводимой случайной выборки")
    parser.add_argument("--as-of", type=date.fromisoformat, default=date(2025, 12, 31),
                        help="дата моделирования (YYYY-MM-DD, по умолчанию 2025-12-31)")
    parser.add_argument("--output", type=Path, default=Path("generated_data.sql"))
    parser.add_argument("--manifest", type=Path, default=Path("scenario_manifest.json"))
    parser.add_argument("--dry-run", action="store_true",
                        help="сгенерировать и проверить объёмы, но не записывать SQL/JSON")
    args = parser.parse_args()
    if not 1 <= args.scale <= MAX_SCALE:
        parser.error(f"--scale/-m должен быть от 1 до {MAX_SCALE}")
    if args.as_of.year < 2024 or args.as_of > date(2100, 12, 31):
        parser.error("--as-of должен быть между 2024-01-01 и 2100-12-31")

    ds, manifests = generate_dataset(args.scale, args.seed, args.as_of)
    validate_counts(ds, args.scale)
    validate_dataset(ds, manifests, args.as_of)
    print("Внутренние проверки FK, UNIQUE, партий, резервов, выдач, возвратов, остатков, истории статусов и лимитов пройдены.")
    if not args.dry_run:
        write_copy_sql(args.output, ds, args.scale, args.seed, args.as_of)
        args.manifest.parent.mkdir(parents=True, exist_ok=True)
        args.manifest.write_text(json.dumps({
            "project": "Ситилинкоры",
            "generator_version": 6,
            "scale": args.scale,
            "seed": args.seed,
            "as_of": args.as_of.isoformat(),
            "fixed_reference_tables": FIXED_COUNTS,
            "rows_per_scale": DEFAULT_ROWS_PER_SCALE,
            "cohorts": manifests,
        }, ensure_ascii=False, indent=2), encoding="utf-8")
        print(f"\nСозданы файлы: {args.output} и {args.manifest}")
    else:
        print("\nDRY RUN: файлы не записывались, база данных не изменялась.")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (RuntimeError, AssertionError, KeyError, StopIteration) as exc:
        print(f"Ошибка генерации: {exc}", file=sys.stderr)
        raise SystemExit(1)
