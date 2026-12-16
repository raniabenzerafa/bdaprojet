-- =====================================================================
-- SouqDZ — 06 : vues et vue matérialisée
-- security_invoker = true : la RLS de l'utilisateur qui interroge s'applique à travers la vue.
-- =====================================================================

-- V1. Suivi de commande côté client : montants, wilaya, paiement, colis
CREATE VIEW v_order_tracking WITH (security_invoker = true) AS
SELECT o.order_id,
       o.customer_id,
       o.order_date,
       o.status,
       w.name           AS ship_to,
       o.subtotal, o.shipping_fee, o.discount, o.total,
       pm.method        AS payment_method,
       pm.status        AS payment_status,
       s.carrier,
       s.tracking_code,
       (o.order_date + w.delivery_days * INTERVAL '1 day')::date AS expected_delivery
FROM orders o
JOIN wilaya w        ON w.wilaya_code = o.ship_wilaya
LEFT JOIN payment pm ON pm.order_id = o.order_id
LEFT JOIN shipment s ON s.order_id = o.order_id;

-- V2. Tableau de bord vendeur : ventes par produit (un vendeur ne voit que ses lignes, via RLS)
CREATE VIEW v_seller_sales WITH (security_invoker = true) AS
SELECT p.seller_id,
       p.product_id,
       p.name,
       p.stock_quantity,
       COUNT(*)                         AS order_lines,
       SUM(oi.quantity)                 AS units_sold,
       SUM(oi.quantity * oi.unit_price) AS gross_sales
FROM order_items oi
JOIN product p ON p.product_id = oi.product_id
GROUP BY p.seller_id, p.product_id, p.name, p.stock_quantity;

-- V3. Fiche produit (catalogue public)
CREATE VIEW v_product_card AS
SELECT p.product_id, p.sku, p.name, p.price, p.stock_quantity, p.tags,
       c.name AS category, s.shop_name, w.name AS seller_wilaya,
       r.review_count, r.avg_rating
FROM product p
JOIN category c ON c.category_id = p.category_id
JOIN seller   s ON s.seller_id   = p.seller_id
JOIN wilaya   w ON w.wilaya_code = s.wilaya_code
LEFT JOIN LATERAL (
    SELECT COUNT(*) AS review_count, ROUND(AVG(rating), 2) AS avg_rating
    FROM review WHERE product_id = p.product_id
) r ON TRUE
WHERE p.is_active;

-- VM. Chiffre d'affaires par wilaya de livraison et par mois
-- (agrégation lourde sur la table d'événements, tolérante à un léger retard -> matérialisée)
CREATE MATERIALIZED VIEW mv_revenue_by_wilaya_month AS
SELECT w.wilaya_code,
       w.name                                   AS wilaya,
       date_trunc('month', o.order_date)::date  AS month,
       COUNT(*)                                 AS orders_count,
       SUM(o.total)                             AS revenue,
       ROUND(AVG(o.total), 2)                   AS avg_basket,
       SUM(o.shipping_fee)                      AS shipping_collected,
       COUNT(*) FILTER (WHERE o.coupon_id IS NOT NULL) AS orders_with_coupon
FROM orders o
JOIN wilaya w ON w.wilaya_code = o.ship_wilaya
WHERE o.status IN ('paid','shipped','delivered')
GROUP BY w.wilaya_code, w.name, date_trunc('month', o.order_date)
WITH DATA;

-- Index unique : sert les lectures et permet REFRESH ... CONCURRENTLY
CREATE UNIQUE INDEX uq_mv_revenue_wilaya_month ON mv_revenue_by_wilaya_month (wilaya_code, month);

CREATE OR REPLACE PROCEDURE refresh_reports()
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    REFRESH MATERIALIZED VIEW CONCURRENTLY mv_revenue_by_wilaya_month;
END;
$$;
