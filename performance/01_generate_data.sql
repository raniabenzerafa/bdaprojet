-- SouqDZ — volume réaliste pour l'étude de performance :
--   1 000 000 commandes, ~2,5 M lignes, paiements et expéditions associés.
--   docker exec -i advdb-postgres psql -U student -d advdb < performance/01_generate_data.sql
\timing on

-- Chargement en masse : le trigger de recalcul (1 UPDATE de orders par ligne insérée) et le
-- contrôle du montant payé sont suspendus ; les montants sont calculés en une passe ensuite.
ALTER TABLE order_items DISABLE TRIGGER trg_order_items_amounts;
ALTER TABLE payment     DISABLE TRIGGER trg_payment_amount;

-- 1. Commandes : wilaya de livraison pondérée (grandes villes plus fréquentes), ~35 mois,
--    statuts réalistes, métadonnées JSONB (canal, appareil, campagne marketing)
INSERT INTO orders (customer_id, ship_wilaya, order_date, status, metadata)
SELECT 1 + (random() * 7999)::int,
       CASE WHEN r2 < 0.18 THEN 16 WHEN r2 < 0.28 THEN 31 WHEN r2 < 0.36 THEN 25
            WHEN r2 < 0.42 THEN 19 ELSE 1 + (random() * 57)::int END,
       TIMESTAMP '2024-01-01' + random() * (TIMESTAMP '2026-11-30' - TIMESTAMP '2024-01-01'),
       CASE WHEN r < 0.62 THEN 'delivered' WHEN r < 0.70 THEN 'shipped' WHEN r < 0.78 THEN 'paid'
            WHEN r < 0.90 THEN 'pending' ELSE 'cancelled' END,
       jsonb_build_object(
         'channel',  CASE WHEN r3 < 0.55 THEN 'mobile_app' WHEN r3 < 0.90 THEN 'web' ELSE 'facebook' END,
         'device',   (ARRAY['android','ios','desktop'])[1 + (random() * 2)::int],
         'campaign', CASE WHEN r4 < 0.002 THEN 'flash_aid'          -- campagne rare (0,2 %)
                          WHEN r4 < 0.05  THEN 'ramadan'
                          WHEN r4 < 0.10  THEN 'black_friday'
                          ELSE 'none' END)
FROM (SELECT random() r, random() r2, random() r3, random() r4 FROM generate_series(1, 1000000)) t;

-- 2. Lignes : 1 à 4 produits distincts par commande, prix figé = prix catalogue
INSERT INTO order_items (order_id, product_id, quantity, unit_price)
SELECT o.order_id, p.product_id, 1 + (o.order_id + k) % 3, p.price
FROM orders o
CROSS JOIN LATERAL generate_series(0, 3) AS k
JOIN product p ON p.product_id = ((o.order_id * 7 + k * 1301) % 25000) + 1
WHERE o.order_id > 4                       -- les 4 commandes de démonstration restent intactes
  AND k < 1 + o.order_id % 4;

-- 3. Montants en une passe (même règle que shipping_fee_for : gratuit dès 10 000 DA)
UPDATE orders o
SET subtotal = s.sub,
    shipping_fee = CASE WHEN s.sub >= 10000 THEN 0 ELSE w.delivery_fee END
FROM (SELECT order_id, SUM(quantity * unit_price) AS sub FROM order_items GROUP BY order_id) s,
     wilaya w
WHERE o.order_id = s.order_id AND w.wilaya_code = o.ship_wilaya AND o.order_id > 4;

-- 4. Paiements (commandes payées, expédiées, livrées) et remboursements (annulées après paiement)
INSERT INTO payment (order_id, amount, method, status, paid_at)
SELECT order_id, total,
       (ARRAY['cib','edahabia','cash_on_delivery'])[1 + order_id % 3],
       CASE WHEN status = 'cancelled' THEN 'refunded' ELSE 'completed' END,
       order_date + INTERVAL '1 hour'
FROM orders
WHERE order_id > 4 AND total > 0
  AND (status IN ('paid','shipped','delivered') OR (status = 'cancelled' AND order_id % 2 = 0));

-- 5. Expéditions (commandes expédiées ou livrées)
INSERT INTO shipment (order_id, carrier, tracking_code, shipped_at, delivered_at)
SELECT order_id, c, upper(left(replace(c, ' ', ''), 3)) || lpad(order_id::text, 10, '0'),
       order_date + INTERVAL '1 day',
       CASE WHEN status = 'delivered' THEN order_date + (2 + order_id % 6) * INTERVAL '1 day' END
FROM (SELECT o.*, (ARRAY['Yalidine','ZR Express','Algerie Poste'])[1 + order_id % 3] AS c
      FROM orders o WHERE status IN ('shipped','delivered') AND order_id > 4) x;

ALTER TABLE order_items ENABLE TRIGGER trg_order_items_amounts;
ALTER TABLE payment     ENABLE TRIGGER trg_payment_amount;

REFRESH MATERIALIZED VIEW mv_revenue_by_wilaya_month;
VACUUM ANALYZE;

SELECT 'orders' AS table_name, count(*) FROM orders
UNION ALL SELECT 'order_items', count(*) FROM order_items
UNION ALL SELECT 'payment',     count(*) FROM payment
UNION ALL SELECT 'shipment',    count(*) FROM shipment
UNION ALL SELECT 'product',     count(*) FROM product
UNION ALL SELECT 'customer',    count(*) FROM customer
UNION ALL SELECT 'review',      count(*) FROM review;
