#!/usr/bin/env bash

set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"

export PGHOST="${PGHOST:-localhost}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${DB_USER:-damin}"
export PGDATABASE="${PGDATABASE:-citylinkory}"
export PGCLIENTENCODING=UTF8

reset=false
dry_run=false
scale=1
generator_args=()

while (($#)); do
    case "$1" in
        --reset)
            reset=true
            shift
            ;;
        --dry-run)
            dry_run=true
            shift
            ;;
        --scale|-m|--seed|--as-of)
            if [[ $# -lt 2 ]]; then
                echo "Ошибка: после $1 необходимо указать значение" >&2
                exit 2
            fi
            generator_args+=("$1" "$2")
            if [[ "$1" == "--scale" || "$1" == "-m" ]]; then
                scale="$2"
            fi
            shift 2
            ;;
        -h|--help)
            cat <<'HELP'
Использование:
  bash rebuild.sh [--reset] [--scale N|-m N] [--seed N] [--as-of YYYY-MM-DD]
  bash rebuild.sh --dry-run [--scale N|-m N] [--seed N] [--as-of YYYY-MM-DD]

Параметры:
  --reset          удалить схему citylinkory и создать её заново
  --scale, -m N    количество независимых наборов данных (1..50)
  --seed N         начальное значение генератора случайных чисел
  --as-of DATE     дата моделирования в формате YYYY-MM-DD
  --dry-run        проверить генерацию и объёмы без подключения к PostgreSQL
  --help, -h       показать эту справку

По умолчанию подключение выполняется как PostgreSQL-пользователь damin.
Для другого пользователя задайте DB_USER, например DB_USER=postgres.
HELP
            exit 0
            ;;
        *)
            echo "Неизвестный аргумент: $1" >&2
            echo "Использование: bash rebuild.sh [--reset] [--scale N|-m N] [--seed N] [--as-of YYYY-MM-DD] [--dry-run]" >&2
            exit 2
            ;;
    esac
done

if ! [[ "$scale" =~ ^[0-9]+$ ]] || (( scale < 1 || scale > 50 )); then
    echo "Ошибка: множитель должен быть целым числом от 1 до 50" >&2
    exit 2
fi

command -v python3 >/dev/null
if $dry_run; then
    python3 generate_data.py "${generator_args[@]}" --dry-run
    exit 0
fi

command -v psql >/dev/null
python3 generate_data.py "${generator_args[@]}" --output generated_data.sql --manifest scenario_manifest.json

if [[ -z "${PGPASSWORD:-}" && -t 0 ]]; then
    read -rsp "Пароль PostgreSQL для пользователя ${PGUSER}: " PGPASSWORD
    printf '\n'
    export PGPASSWORD
    trap 'unset PGPASSWORD' EXIT
fi

psql_cmd=(psql -X -v ON_ERROR_STOP=1)
printf 'Подключение: %s@%s:%s/%s; scale=%s\n' "$PGUSER" "$PGHOST" "$PGPORT" "$PGDATABASE" "$scale"
"${psql_cmd[@]}" -c 'SELECT current_database(), current_user;'

schema_exists=$("${psql_cmd[@]}" -Atqc "SELECT EXISTS (SELECT 1 FROM pg_catalog.pg_namespace WHERE nspname = 'citylinkory');")
if [[ "$schema_exists" == "t" && "$reset" != true ]]; then
    echo "Ошибка: схема citylinkory уже существует. Для полного пересоздания добавь --reset." >&2
    exit 1
fi
if [[ "$schema_exists" == "t" && "$reset" == true ]]; then
    schema_owner=$("${psql_cmd[@]}" -Atqc "SELECT pg_get_userbyid(nspowner) FROM pg_catalog.pg_namespace WHERE nspname = 'citylinkory';")
    current_is_superuser=$("${psql_cmd[@]}" -Atqc "SELECT rolsuper FROM pg_catalog.pg_roles WHERE rolname = current_user;")
    if [[ "$schema_owner" != "$PGUSER" && "$current_is_superuser" != "t" ]]; then
        echo "Ошибка: схема citylinkory принадлежит роли '$schema_owner', а подключение выполнено как '$PGUSER'." >&2
        echo "Один раз передай схему владельцу $PGUSER: ALTER SCHEMA citylinkory OWNER TO $PGUSER; (выполни от имени владельца или администратора)." >&2
        exit 1
    fi
fi

if $reset; then
    printf 'Удаление схемы citylinkory. Все данные этой схемы будут потеряны.\n'
    "${psql_cmd[@]}" -f reset.sql
fi

"${psql_cmd[@]}" -f schema.sql
"${psql_cmd[@]}" -f seed.sql
"${psql_cmd[@]}" -f generated_data.sql
"${psql_cmd[@]}" -f check.sql

printf '\nГотово: схема создана, данные загружены, проверки выполнены.\n'
printf 'Контрольные сценарии: %s/scenario_manifest.json\n' "$PWD"