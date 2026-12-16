-- =====================================================================
-- SouqDZ — 03 : fonctions PL/pgSQL
-- =====================================================================

-- Identité applicative (positionnée par l'application après authentification) :
--   SET app.customer_id = '<id>'   ou   SET app.seller_id = '<id>'
-- Utilisées par les politiques RLS et par les procédures SECURITY DEFINER.
CREATE OR REPLACE FUNCTION app_customer() RETURNS INTEGER
LANGUAGE sql STABLE AS $$
    SELECT NULLIF(current_setting('app.customer_id', true), '')::INTEGER;
$$;

CREATE OR REPLACE FUNCTION app_seller() RETURNS INTEGER
LANGUAGE sql STABLE AS $$
    SELECT NULLIF(current_setting('app.seller_id', true), '')::INTEGER;
$$;

-- F1. Frais de livraison : gratuits à partir de 10 000 DA, sinon tarif de la wilaya
CREATE OR REPLACE FUNCTION shipping_fee_for(p_wilaya SMALLINT, p_subtotal NUMERIC)
RETURNS NUMERIC(8,2)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    v_fee NUMERIC(8,2);
BEGIN
    IF p_subtotal >= 10000 THEN
        RETURN 0;
    END IF;
    SELECT delivery_fee INTO v_fee FROM wilaya WHERE wilaya_code = p_wilaya;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Wilaya % inconnue', p_wilaya;
    END IF;
    RETURN v_fee;
END;
$$;

-- F2. Remise d'un coupon sur un sous-total (pourcentage plafonné). 0 si pas de coupon.
-- La validité (dates, nombre d'utilisations) est vérifiée une seule fois, dans place_order.
CREATE OR REPLACE FUNCTION coupon_discount(p_coupon_id INTEGER, p_subtotal NUMERIC)
RETURNS NUMERIC(10,2)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    v_pct  SMALLINT;
    v_max  NUMERIC(10,2);
BEGIN
    IF p_coupon_id IS NULL OR p_subtotal <= 0 THEN
        RETURN 0;
    END IF;
    SELECT discount_percent, max_discount INTO v_pct, v_max
    FROM coupon WHERE coupon_id = p_coupon_id;
    RETURN LEAST(ROUND(p_subtotal * v_pct / 100.0, 2), v_max, p_subtotal);
END;
$$;

-- F3. Note moyenne d'un produit (NULL s'il n'a aucun avis)
CREATE OR REPLACE FUNCTION product_avg_rating(p_product_id INTEGER)
RETURNS NUMERIC(3,2)
LANGUAGE plpgsql STABLE AS $$
DECLARE
    v_avg NUMERIC(3,2);
BEGIN
    SELECT ROUND(AVG(rating), 2) INTO v_avg FROM review WHERE product_id = p_product_id;
    RETURN v_avg;
END;
$$;

-- F4. Revenu net d'un vendeur sur une période (ventes non annulées - commission de la plateforme)
CREATE OR REPLACE FUNCTION seller_net_revenue(p_seller_id INTEGER, p_from DATE, p_to DATE)
RETURNS NUMERIC(14,2)
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_gross NUMERIC(14,2);
    v_rate  NUMERIC(4,2);
BEGIN
    IF app_seller() IS DISTINCT FROM p_seller_id THEN
        RAISE EXCEPTION 'Accès refusé';
    END IF;
    SELECT commission_rate INTO v_rate FROM seller WHERE seller_id = p_seller_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Vendeur % inconnu', p_seller_id;
    END IF;

    SELECT COALESCE(SUM(oi.quantity * oi.unit_price), 0) INTO v_gross
    FROM order_items oi
    JOIN orders  o ON o.order_id = oi.order_id
    JOIN product p ON p.product_id = oi.product_id
    WHERE p.seller_id = p_seller_id
      AND o.status IN ('paid','shipped','delivered')
      AND o.order_date >= p_from AND o.order_date < p_to + 1;

    RETURN ROUND(v_gross * (1 - v_rate / 100), 2);
END;
$$;

-- F5. Recalcul des montants d'une commande (appelée par le trigger sur order_items).
-- Le total lui-même est une colonne générée : seuls ses trois composants sont recalculés.
CREATE OR REPLACE FUNCTION recalc_order_amounts(p_order_id INTEGER)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_sub NUMERIC(12,2);
BEGIN
    SELECT COALESCE(SUM(quantity * unit_price), 0) INTO v_sub
    FROM order_items WHERE order_id = p_order_id;

    UPDATE orders
    SET subtotal     = v_sub,
        discount     = coupon_discount(coupon_id, v_sub),
        shipping_fee = CASE WHEN v_sub = 0 THEN 0 ELSE shipping_fee_for(ship_wilaya, v_sub) END
    WHERE order_id = p_order_id;
END;
$$;
