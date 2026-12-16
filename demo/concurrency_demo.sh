#!/usr/bin/env bash
# Démo de concurrence SouqDZ : deux clients valident EN MÊME TEMPS une commande portant
# sur le DERNIER exemplaire du produit 1 avec le coupon FLASH50 (1 seule utilisation).
#   1) version naïve      -> 2 commandes acceptées, stock et coupon faux : LOST UPDATE
#   2) place_order        -> 1 seule commande, la 2e est refusée (SELECT ... FOR UPDATE)
# Usage : bash demo/concurrency_demo.sh
#   (autre accès : PSQL="psql -h localhost -U student -d advdb" bash demo/concurrency_demo.sh)
PSQL=${PSQL:-"docker exec -i advdb-postgres psql -U student -d advdb"}
DIR="$(cd "$(dirname "$0")" && pwd)"
q() { $PSQL -X -q -t -A -c "$1"; }

STOCK0=$(q "SELECT stock_quantity FROM product WHERE product_id = 1")
USED0=$(q "SELECT used_count FROM coupon WHERE code = 'FLASH50'")
$PSQL -X -q < "$DIR/concurrency_unsafe.sql"
# Clients dédiés (ids 90001-90004, hors du jeu de données) -> nettoyage sans risque
q "INSERT INTO customer (customer_id, first_name, last_name, email) VALUES
   (90001,'Demo','A','demo-a@souqdz.dz'),(90002,'Demo','B','demo-b@souqdz.dz'),
   (90003,'Demo','C','demo-c@souqdz.dz'),(90004,'Demo','D','demo-d@souqdz.dz')
   ON CONFLICT DO NOTHING"

reset_state() {
  q "DELETE FROM order_event WHERE order_id IN (SELECT order_id FROM orders WHERE customer_id BETWEEN 90001 AND 90004);
     DELETE FROM order_items WHERE order_id IN (SELECT order_id FROM orders WHERE customer_id BETWEEN 90001 AND 90004);
     DELETE FROM orders WHERE customer_id BETWEEN 90001 AND 90004;
     UPDATE product SET stock_quantity = 1 WHERE product_id = 1;
     UPDATE coupon SET used_count = 0 WHERE code = 'FLASH50'"
}
report() {
  echo "  commandes créées : $(q "SELECT count(*) FROM orders WHERE customer_id IN ($1)")   (1 seul exemplaire, 1 seul coupon !)"
  echo "  stock final      : $(q 'SELECT stock_quantity FROM product WHERE product_id = 1')"
  echo "  coupon FLASH50   : $(q "SELECT used_count || ' / ' || max_uses FROM coupon WHERE code = 'FLASH50'") utilisation(s) comptée(s)"
}

echo "=== 1. VERSION NAÏVE (lecture sans verrou, puis écriture) ==="
reset_state
$PSQL -X -q -c "CALL place_order_unsafe(90001, 1, 'FLASH50')" 2>&1 | sed 's/^/  A : /' &
$PSQL -X -q -c "CALL place_order_unsafe(90002, 1, 'FLASH50')" 2>&1 | sed 's/^/  B : /' &
wait
report "90001,90002"

echo
echo "=== 2. place_order (SELECT ... FOR UPDATE) ==="
reset_state
# A prend les verrous puis garde sa transaction ouverte 2 s ; B arrive pendant ce temps et attend.
$PSQL -X -q -c "BEGIN; SET app.customer_id = '90003';
  CALL place_order(90003, ARRAY[ROW(1,1)::cart_line], 25::SMALLINT, 'FLASH50', NULL);
  SELECT pg_sleep(2); COMMIT;" 2>&1 | grep ERROR | sed 's/^/  A : /' &
sleep 0.5
$PSQL -X -q -c "SET app.customer_id = '90004';
  CALL place_order(90004, ARRAY[ROW(1,1)::cart_line], 25::SMALLINT, 'FLASH50', NULL)" 2>&1 | grep ERROR | sed 's/^/  B : /' &
wait
report "90003,90004"

echo
echo "=== 3. place_order, stock suffisant (50) : seul le coupon est disputé ==="
reset_state
q "UPDATE product SET stock_quantity = 50 WHERE product_id = 1"
$PSQL -X -q -c "BEGIN; SET app.customer_id = '90003';
  CALL place_order(90003, ARRAY[ROW(1,1)::cart_line], 25::SMALLINT, 'FLASH50', NULL);
  SELECT pg_sleep(2); COMMIT;" 2>&1 | grep ERROR | sed 's/^/  A : /' &
sleep 0.5
$PSQL -X -q -c "SET app.customer_id = '90004';
  CALL place_order(90004, ARRAY[ROW(1,1)::cart_line], 25::SMALLINT, 'FLASH50', NULL)" 2>&1 | grep ERROR | sed 's/^/  B : /' &
wait
echo "  commandes avec FLASH50 : $(q "SELECT count(*) FROM orders o JOIN coupon c USING (coupon_id) WHERE c.code = 'FLASH50' AND o.customer_id BETWEEN 90003 AND 90004")"
echo "  coupon FLASH50         : $(q "SELECT used_count || ' / ' || max_uses FROM coupon WHERE code = 'FLASH50'")"

# --- Remise en état : aucune trace de la démo
q "DELETE FROM order_event WHERE order_id IN (SELECT order_id FROM orders WHERE customer_id BETWEEN 90001 AND 90004);
   DELETE FROM order_items WHERE order_id IN (SELECT order_id FROM orders WHERE customer_id BETWEEN 90001 AND 90004);
   DELETE FROM orders   WHERE customer_id BETWEEN 90001 AND 90004;
   DELETE FROM customer WHERE customer_id BETWEEN 90001 AND 90004;
   UPDATE product SET stock_quantity = $STOCK0 WHERE product_id = 1;
   UPDATE coupon  SET used_count = $USED0 WHERE code = 'FLASH50';
   DROP PROCEDURE IF EXISTS place_order_unsafe(INTEGER, INTEGER, VARCHAR)"
echo
echo "(état initial restauré : stock du produit 1 = $STOCK0, FLASH50 = $USED0 utilisation)"
