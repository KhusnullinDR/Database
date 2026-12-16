- консоль от админа
sudo -u postgres psql

- вход под собой
psql -h localhost -U damin -d citylinkory

- завершаем все подключения
SELECT pg_terminate_backend(pid)
FROM pg_stat_activity
WHERE datname = 'citylinkory'
  AND pid <> pg_backend_pid();

- удаляем базу
DROP DATABASE IF EXISTS citylinkory;

- создаём базу
CREATE DATABASE citylinkory OWNER damin;

- запуск скрипта
bash rebuild.sh --reset --scale 1 --seed 83 --as-of 2025-12-31

- настройка порядка просмотра схем при поиске таблиц на подключение
SET search_path TO citylinkory, public;

- настройка порядка просмотра схем при поиске таблиц навсегда
ALTER DATABASE citylinkory
SET search_path TO citylinkory, public;

- установка триггеров
psql -X -v ON_ERROR_STOP=1 -h localhost -U damin -d citylinkory -f install_lab6.sql

- запуск тестов
psql -X -v ON_ERROR_STOP=1 -h localhost -U damin -d citylinkory -f test/run_all.sql