-- SouqDZ — étude de performance : 3 requêtes mesurées AVANT puis APRÈS index.
--   docker exec -i advdb-postgres psql -U student -d advdb < performance/02_benchmark.sql > performance/results.txt
-- Pré-requis : performance/01_generate_data.sql. Rejouable (les index d'étude sont d'abord supprimés).
\timing off
\pset pager off

DROP INDEX IF EXISTS idx_orders_wilaya_date;
DROP INDEX IF EXISTS idx_orders_metadata_gin;
DROP INDEX IF EXISTS idx_items_product;
ANALYZE orders, order_items;

\echo '################ AVANT INDEX ################'

\echo '--- Q1 : tableau de bord logistique — commandes à livrer à Constantine en juin 2026'
EXPLAIN (ANALYZE, BUFFERS)
SELECT order_id, order_date, status, total
FROM orders
WHERE ship_wilaya = 25
  AND order_date >= '2026-06-01' AND order_date < '2026-07-01'
ORDER BY order_date;

\echo '--- Q2 : marketing — commandes de la campagne flash_aid passées depuis l''application mobile (JSONB)'
EXPLAIN (ANALYZE, BUFFERS)
SELECT order_id, order_date, total
FROM orders
WHERE metadata @> '{"campaign": "flash_aid", "channel": "mobile_app"}';

\echo '--- Q3 : fiche vendeur — historique des ventes du produit 4242 (order_items -> orders)'
EXPLAIN (ANALYZE, BUFFERS)
SELECT o.order_date, oi.quantity, oi.unit_price
FROM order_items oi
JOIN orders o ON o.order_id = oi.order_id
WHERE oi.product_id = 4242
  AND o.status <> 'cancelled'
ORDER BY o.order_date DESC;

\echo '--- Coût d''écriture AVANT : 3 insertions de 50 000 commandes (annulées par ROLLBACK)'
BEGIN;
EXPLAIN (ANALYZE, TIMING OFF) INSERT INTO orders (customer_id, ship_wilaya, metadata)
SELECT 1 + (random()*7999)::int, 1 + (random()*57)::int, '{"channel":"web","campaign":"none"}' FROM generate_series(1, 50000);
ROLLBACK;
BEGIN;
EXPLAIN (ANALYZE, TIMING OFF) INSERT INTO orders (customer_id, ship_wilaya, metadata)
SELECT 1 + (random()*7999)::int, 1 + (random()*57)::int, '{"channel":"web","campaign":"none"}' FROM generate_series(1, 50000);
ROLLBACK;
BEGIN;
EXPLAIN (ANALYZE, TIMING OFF) INSERT INTO orders (customer_id, ship_wilaya, metadata)
SELECT 1 + (random()*7999)::int, 1 + (random()*57)::int, '{"channel":"web","campaign":"none"}' FROM generate_series(1, 50000);
ROLLBACK;

\echo '################ CRÉATION DES INDEX ################'
-- Q1 : B-tree composite — égalité sur la wilaya, puis plage + tri sur la date (pas de tri en mémoire)
CREATE INDEX idx_orders_wilaya_date ON orders (ship_wilaya, order_date);
-- Q2 : GIN sur la colonne JSONB ; jsonb_path_ops = index plus compact, dédié à l'opérateur @>
CREATE INDEX idx_orders_metadata_gin ON orders USING GIN (metadata jsonb_path_ops);
-- Q3 : B-tree sur la clé étrangère product_id : la PK (order_id, product_id) commence par
--      order_id, elle ne sert donc pas une recherche par produit seul
CREATE INDEX idx_items_product ON order_items (product_id);
VACUUM ANALYZE orders, order_items;

\echo '################ APRÈS INDEX ################'

\echo '--- Q1 après'
EXPLAIN (ANALYZE, BUFFERS)
SELECT order_id, order_date, status, total
FROM orders
WHERE ship_wilaya = 25
  AND order_date >= '2026-06-01' AND order_date < '2026-07-01'
ORDER BY order_date;

\echo '--- Q2 après'
EXPLAIN (ANALYZE, BUFFERS)
SELECT order_id, order_date, total
FROM orders
WHERE metadata @> '{"campaign": "flash_aid", "channel": "mobile_app"}';

\echo '--- Q3 après'
EXPLAIN (ANALYZE, BUFFERS)
SELECT o.order_date, oi.quantity, oi.unit_price
FROM order_items oi
JOIN orders o ON o.order_id = oi.order_id
WHERE oi.product_id = 4242
  AND o.status <> 'cancelled'
ORDER BY o.order_date DESC;

\echo '--- Coût d''écriture APRÈS (B-tree composite + GIN sur orders)'
BEGIN;
EXPLAIN (ANALYZE, TIMING OFF) INSERT INTO orders (customer_id, ship_wilaya, metadata)
SELECT 1 + (random()*7999)::int, 1 + (random()*57)::int, '{"channel":"web","campaign":"none"}' FROM generate_series(1, 50000);
ROLLBACK;
BEGIN;
EXPLAIN (ANALYZE, TIMING OFF) INSERT INTO orders (customer_id, ship_wilaya, metadata)
SELECT 1 + (random()*7999)::int, 1 + (random()*57)::int, '{"channel":"web","campaign":"none"}' FROM generate_series(1, 50000);
ROLLBACK;
BEGIN;
EXPLAIN (ANALYZE, TIMING OFF) INSERT INTO orders (customer_id, ship_wilaya, metadata)
SELECT 1 + (random()*7999)::int, 1 + (random()*57)::int, '{"channel":"web","campaign":"none"}' FROM generate_series(1, 50000);
ROLLBACK;

\echo '################ STOCKAGE (compromis) ################'
SELECT indexrelname AS index, pg_size_pretty(pg_relation_size(indexrelid)) AS taille
FROM pg_stat_user_indexes
WHERE indexrelname IN ('idx_orders_wilaya_date','idx_orders_metadata_gin','idx_items_product')
ORDER BY indexrelname;
SELECT relname AS table, pg_size_pretty(pg_relation_size(oid)) AS taille_table
FROM pg_class WHERE relname IN ('orders','order_items') ORDER BY relname;
