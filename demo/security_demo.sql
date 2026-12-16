-- Démo sécurité SouqDZ (à lancer en tant que student ; SET ROLE simule chaque rôle métier)
--   docker exec -i advdb-postgres psql -U student -d advdb < demo/security_demo.sql
-- Rejouable : les objets créés sont annulés par ROLLBACK à la fin.
\set ON_ERROR_STOP off
\set ON_ERROR_ROLLBACK on
\pset pager off
BEGIN;

\echo '=== CLIENT ==='
\echo '--- 1. app_customer sans identité : aucune commande visible (RLS)'
SET ROLE app_customer;
SELECT count(*) AS commandes_visibles FROM orders;

\echo '--- 2. identifié comme client 1 : il ne voit que SES commandes (y compris à travers la vue)'
SET app.customer_id = '1';
SELECT order_id, status, ship_to, total, tracking_code FROM v_order_tracking;
SELECT count(*) AS clients_visibles FROM customer;                 -- 1 : lui-même

\echo '--- 3. écrire directement dans orders / payment / product : refusé'
UPDATE orders SET status = 'delivered' WHERE order_id = 4;           -- permission denied
INSERT INTO payment (order_id, amount, method) VALUES (1, 1, 'cib'); -- permission denied
UPDATE product SET price = 1 WHERE product_id = 1;                   -- permission denied

\echo '--- 4. commander pour un autre client : refusé par la procédure'
CALL place_order(2, ARRAY[ROW(50,1)::cart_line], 25::SMALLINT, NULL, NULL);

\echo '--- 5. avis sans achat livré : refusé par le trigger (achat vérifié)'
INSERT INTO review (customer_id, product_id, rating, comment) VALUES (1, 999, 5, 'faux avis');

\echo '--- 6. modifier son téléphone : autorisé ; son e-mail : refusé (privilège par colonne)'
UPDATE customer SET phone = '0661000001' WHERE customer_id = 1;
UPDATE customer SET email = 'pirate@x.dz' WHERE customer_id = 1;

\echo '--- 7. expédier sa propre commande : refusé (logistique réservée à l''admin)'
CALL ship_order(4, 'Yalidine');
RESET ROLE;

\echo '=== VENDEUR ==='
\echo '--- 8. app_seller identifié comme vendeur 3 : ses lignes de commande uniquement'
SET ROLE app_seller;
SET app.seller_id = '3';
SELECT product_id, name, units_sold, gross_sales FROM v_seller_sales;
SELECT order_id, status, ship_wilaya FROM orders;                     -- commandes contenant ses produits
SELECT customer_id FROM orders;                                       -- colonne interdite au vendeur

SELECT seller_net_revenue(3, '2026-01-01', '2027-12-31') AS revenu_net;   -- son revenu
SELECT seller_net_revenue(4, '2026-01-01', '2027-12-31');                  -- autre vendeur : refusé

\echo '--- 9. il modifie le prix de SON produit (2) : OK et tracé dans price_event'
UPDATE product SET price = price - 10 WHERE product_id = 2;
SELECT product_id, old_price, new_price, actor FROM price_event WHERE product_id = 2;

\echo '--- 10. ... mais pas celui d''un autre vendeur (produit 3 -> vendeur 4) : 0 ligne'
UPDATE product SET price = 1 WHERE product_id = 3;

\echo '--- 11. il ne peut pas créer un produit au nom d''un autre vendeur (WITH CHECK)'
INSERT INTO product (seller_id, category_id, sku, name, price, stock_quantity)
VALUES (5, 1, 'SDZ-TEST01', 'Produit pirate', 1000, 1);
RESET ROLE;

\echo '=== ADMIN ==='
SET ROLE app_admin;
SELECT count(*) AS toutes_les_commandes FROM orders;
CALL refresh_reports();
SELECT wilaya, month, orders_count, revenue FROM mv_revenue_by_wilaya_month ORDER BY revenue DESC LIMIT 3;
RESET ROLE;

ROLLBACK;
