-- =====================================================================
-- SouqDZ — 07 : modèle de sécurité
-- Trois rôles MÉTIER (et non une simple hiérarchie lecture/écriture) :
--   app_customer : un acheteur — catalogue + SES commandes, paiements, colis, souhaits, avis
--   app_seller   : un vendeur  — catalogue + SES produits et les lignes de commande qui les concernent
--   app_admin    : la plateforme — tout, plus la logistique (expédition, livraison) et les rapports
-- Identité : SET app.customer_id / SET app.seller_id (positionné par l'application).
-- =====================================================================

CREATE ROLE app_customer NOLOGIN;
CREATE ROLE app_seller   NOLOGIN;
CREATE ROLE app_admin    NOLOGIN;

-- Comptes de démonstration (lab uniquement)
CREATE ROLE customer_user LOGIN PASSWORD 'customer' IN ROLE app_customer;
CREATE ROLE seller_user   LOGIN PASSWORD 'seller'   IN ROLE app_seller;
CREATE ROLE admin_user    LOGIN PASSWORD 'admin'    IN ROLE app_admin;

-- ===== 1. Tout fermer par défaut =====
REVOKE ALL ON ALL TABLES    IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC;
REVOKE EXECUTE ON ALL ROUTINES IN SCHEMA public FROM PUBLIC;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO app_customer, app_seller, app_admin;

-- ===== 2. Catalogue public (les trois rôles) =====
GRANT SELECT ON wilaya, category, product, review, v_product_card
    TO app_customer, app_seller;
-- Le vendeur voit le nom de la boutique des autres, pas leur e-mail (privilège par colonne)
GRANT SELECT (seller_id, shop_name, wilaya_code) ON seller TO app_customer, app_seller;
GRANT EXECUTE ON FUNCTION app_customer(), app_seller(), product_avg_rating(INTEGER),
                          shipping_fee_for(SMALLINT, NUMERIC)
    TO app_customer, app_seller;

-- ===== 3. app_customer =====
GRANT SELECT ON customer, orders, order_items, payment, shipment, wishlist, v_order_tracking
    TO app_customer;
GRANT UPDATE (phone, address) ON customer TO app_customer;     -- ni e-mail ni nom
GRANT INSERT, DELETE ON wishlist TO app_customer;
GRANT INSERT, UPDATE (rating, comment), DELETE ON review TO app_customer;
-- Commandes, paiements, stock : AUCUNE écriture directe -> procédures contrôlées uniquement
GRANT EXECUTE ON PROCEDURE
    place_order(INTEGER, cart_line[], SMALLINT, VARCHAR, INTEGER),
    pay_order(INTEGER, VARCHAR),
    cancel_order(INTEGER),
    register_customer(VARCHAR, VARCHAR, VARCHAR, VARCHAR, address_type, INTEGER)
    TO app_customer;

-- ===== 4. app_seller =====
-- Sur les commandes, le vendeur ne voit que des colonnes non personnelles (pas de client, pas de total)
GRANT SELECT (order_id, order_date, status, ship_wilaya) ON orders TO app_seller;
GRANT SELECT ON order_items, v_seller_sales, price_event TO app_seller;
GRANT INSERT (seller_id, category_id, sku, name, description, price, stock_quantity, tags, attributes, package)
    ON product TO app_seller;
GRANT UPDATE (name, description, price, stock_quantity, tags, attributes, package, is_active)
    ON product TO app_seller;
GRANT USAGE ON SEQUENCE product_product_id_seq TO app_seller;
GRANT EXECUTE ON FUNCTION seller_net_revenue(INTEGER, DATE, DATE) TO app_seller;

-- ===== 5. app_admin : tous les droits (et une politique RLS « tout voir », section 6) =====
GRANT ALL PRIVILEGES ON ALL TABLES    IN SCHEMA public TO app_admin;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO app_admin;
GRANT EXECUTE ON ALL ROUTINES IN SCHEMA public TO app_admin;
GRANT SELECT ON mv_revenue_by_wilaya_month TO app_admin;
-- la logistique n'est PAS accessible aux clients ni aux vendeurs
REVOKE EXECUTE ON PROCEDURE ship_order(INTEGER, VARCHAR), confirm_delivery(INTEGER)
    FROM app_customer, app_seller;

-- ===== 6. Row-Level Security =====
ALTER TABLE customer    ENABLE ROW LEVEL SECURITY;
ALTER TABLE orders      ENABLE ROW LEVEL SECURITY;
ALTER TABLE order_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE payment     ENABLE ROW LEVEL SECURITY;
ALTER TABLE shipment    ENABLE ROW LEVEL SECURITY;
ALTER TABLE wishlist    ENABLE ROW LEVEL SECURITY;
ALTER TABLE review      ENABLE ROW LEVEL SECURITY;
ALTER TABLE product     ENABLE ROW LEVEL SECURITY;

-- --- Côté client : uniquement ses propres lignes
CREATE POLICY customer_self ON customer FOR ALL TO app_customer
    USING (customer_id = app_customer()) WITH CHECK (customer_id = app_customer());

CREATE POLICY orders_customer ON orders FOR SELECT TO app_customer
    USING (customer_id = app_customer());

CREATE POLICY items_customer ON order_items FOR SELECT TO app_customer
    USING (EXISTS (SELECT 1 FROM orders o WHERE o.order_id = order_items.order_id));

CREATE POLICY payment_customer ON payment FOR SELECT TO app_customer
    USING (EXISTS (SELECT 1 FROM orders o WHERE o.order_id = payment.order_id));

CREATE POLICY shipment_customer ON shipment FOR SELECT TO app_customer
    USING (EXISTS (SELECT 1 FROM orders o WHERE o.order_id = shipment.order_id));

CREATE POLICY wishlist_customer ON wishlist FOR ALL TO app_customer
    USING (customer_id = app_customer()) WITH CHECK (customer_id = app_customer());

-- --- Côté vendeur : ses produits, et seulement les lignes / commandes qui les contiennent
CREATE POLICY items_seller ON order_items FOR SELECT TO app_seller
    USING (EXISTS (SELECT 1 FROM product p
                   WHERE p.product_id = order_items.product_id
                     AND p.seller_id = app_seller()));

CREATE POLICY orders_seller ON orders FOR SELECT TO app_seller
    USING (EXISTS (SELECT 1 FROM order_items oi WHERE oi.order_id = orders.order_id));
    -- order_items est lui-même filtré par items_seller : pas de cycle (items_seller ne lit pas orders)

-- --- Produits : lecture publique, écriture réservée au vendeur propriétaire
CREATE POLICY product_read ON product FOR SELECT TO app_customer, app_seller USING (true);
CREATE POLICY product_seller_insert ON product FOR INSERT TO app_seller
    WITH CHECK (seller_id = app_seller());
CREATE POLICY product_seller_update ON product FOR UPDATE TO app_seller
    USING (seller_id = app_seller()) WITH CHECK (seller_id = app_seller());

-- --- Avis : lecture publique, écriture de ses propres avis
CREATE POLICY review_read ON review FOR SELECT TO app_customer, app_seller USING (true);
CREATE POLICY review_insert ON review FOR INSERT TO app_customer
    WITH CHECK (customer_id = app_customer());
CREATE POLICY review_update ON review FOR UPDATE TO app_customer
    USING (customer_id = app_customer()) WITH CHECK (customer_id = app_customer());
CREATE POLICY review_delete ON review FOR DELETE TO app_customer
    USING (customer_id = app_customer());

-- --- Administrateur : voit et modifie toutes les lignes
-- (politiques explicites plutôt que l'attribut BYPASSRLS, qui n'est pas hérité par admin_user)
CREATE POLICY customer_admin ON customer    FOR ALL TO app_admin USING (true) WITH CHECK (true);
CREATE POLICY orders_admin   ON orders      FOR ALL TO app_admin USING (true) WITH CHECK (true);
CREATE POLICY items_admin    ON order_items FOR ALL TO app_admin USING (true) WITH CHECK (true);
CREATE POLICY payment_admin  ON payment     FOR ALL TO app_admin USING (true) WITH CHECK (true);
CREATE POLICY shipment_admin ON shipment    FOR ALL TO app_admin USING (true) WITH CHECK (true);
CREATE POLICY wishlist_admin ON wishlist    FOR ALL TO app_admin USING (true) WITH CHECK (true);
CREATE POLICY review_admin   ON review      FOR ALL TO app_admin USING (true) WITH CHECK (true);
CREATE POLICY product_admin  ON product     FOR ALL TO app_admin USING (true) WITH CHECK (true);

-- Remarque : le propriétaire des tables (student, superutilisateur du lab) contourne la RLS ;
-- les démos utilisent donc SET ROLE app_customer / app_seller / app_admin.

ALTER TABLE price_event ENABLE ROW LEVEL SECURITY;
CREATE POLICY price_event_seller ON price_event FOR SELECT TO app_seller
  USING (EXISTS (SELECT 1 FROM product p WHERE p.product_id=price_event.product_id AND p.seller_id=app_seller()));
CREATE POLICY price_event_admin ON price_event FOR ALL TO app_admin USING (true) WITH CHECK (true);
