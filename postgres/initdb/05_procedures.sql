-- =====================================================================
-- SouqDZ — 05 : procédures métier
-- =====================================================================

-- ---------------------------------------------------------------------
-- OPÉRATION CRITIQUE : place_order
-- Deux ressources partagées sont consommées en même temps :
--   * le stock de chaque produit,
--   * les utilisations restantes d'un coupon (ex. FLASH50 : 1 seule utilisation).
-- Anomalie évitée : LOST UPDATE (deux transactions lisent la même valeur puis
-- écrivent chacune la leur) -> survente du stock / coupon utilisé plus que prévu.
-- Technique : VERROUILLAGE PESSIMISTE EXPLICITE (SELECT ... FOR UPDATE) en
-- READ COMMITTED. Une session concurrente se bloque sur la ligne verrouillée, puis
-- relit la version validée : la vérification et l'écriture se font sur une valeur à jour.
-- Anti-deadlock : produits verrouillés par product_id croissant, puis le coupon
-- (toujours dans le même ordre pour toutes les transactions).
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE place_order(
    p_customer_id  INTEGER,
    p_lines        cart_line[],
    p_ship_wilaya  SMALLINT,
    p_coupon_code  VARCHAR DEFAULT NULL,
    INOUT p_order_id INTEGER DEFAULT NULL
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    r          RECORD;
    v_stock    INTEGER;
    v_price    NUMERIC(10,2);
    v_active   BOOLEAN;
    v_coupon   coupon%ROWTYPE;
BEGIN
    IF app_customer() IS DISTINCT FROM p_customer_id THEN
        RAISE EXCEPTION 'Accès refusé : commande au nom d''un autre client';
    END IF;
    IF p_lines IS NULL OR cardinality(p_lines) = 0 THEN
        RAISE EXCEPTION 'Panier vide';
    END IF;

    -- 1. Coupon : verrouillé APRÈS les produits (voir boucle) ; ici on ne fait que le lire
    --    pour échouer tôt si le code n'existe pas.
    IF p_coupon_code IS NOT NULL AND NOT EXISTS
         (SELECT 1 FROM coupon WHERE code = upper(p_coupon_code)) THEN
        RAISE EXCEPTION 'Coupon % inconnu', p_coupon_code;
    END IF;

    INSERT INTO orders (customer_id, ship_wilaya, metadata)
    VALUES (p_customer_id, p_ship_wilaya, '{"channel":"web"}')
    RETURNING order_id INTO p_order_id;

    -- 2. Produits : lignes regroupées (doublons fusionnés) et verrouillées dans l'ordre
    FOR r IN
        SELECT l.product_id, SUM(l.quantity)::INTEGER AS qty
        FROM unnest(p_lines) AS l
        GROUP BY l.product_id
        ORDER BY l.product_id
    LOOP
        IF r.qty IS NULL OR r.qty <= 0 THEN
            RAISE EXCEPTION 'Quantité invalide pour le produit %', r.product_id;
        END IF;

        SELECT stock_quantity, price, is_active
        INTO v_stock, v_price, v_active
        FROM product
        WHERE product_id = r.product_id
        FOR UPDATE;                       -- verrou de ligne tenu jusqu'au COMMIT

        IF NOT FOUND OR NOT v_active THEN
            RAISE EXCEPTION 'Produit % indisponible', r.product_id;
        END IF;
        IF v_stock < r.qty THEN
            RAISE EXCEPTION 'Stock insuffisant pour le produit % (reste %, demandé %)',
                            r.product_id, v_stock, r.qty;
        END IF;

        -- Sûr : la ligne est verrouillée, v_stock est la valeur validée la plus récente
        UPDATE product SET stock_quantity = v_stock - r.qty WHERE product_id = r.product_id;

        INSERT INTO order_items (order_id, product_id, quantity, unit_price)
        VALUES (p_order_id, r.product_id, r.qty, v_price);
    END LOOP;

    -- 3. Coupon : verrouillé, vérifié, consommé
    IF p_coupon_code IS NOT NULL THEN
        SELECT * INTO v_coupon FROM coupon WHERE code = upper(p_coupon_code) FOR UPDATE;
        IF CURRENT_DATE NOT BETWEEN v_coupon.valid_from AND v_coupon.valid_to THEN
            RAISE EXCEPTION 'Coupon % expiré', v_coupon.code;
        END IF;
        IF v_coupon.used_count >= v_coupon.max_uses THEN
            RAISE EXCEPTION 'Coupon % épuisé (% / % utilisations)',
                            v_coupon.code, v_coupon.used_count, v_coupon.max_uses;
        END IF;
        UPDATE coupon SET used_count = v_coupon.used_count + 1 WHERE coupon_id = v_coupon.coupon_id;
        UPDATE orders SET coupon_id = v_coupon.coupon_id WHERE order_id = p_order_id;
        PERFORM recalc_order_amounts(p_order_id);   -- applique la remise
    END IF;
END;
$$;

-- Paiement (verrou FOR UPDATE sur la commande : pas de double paiement)
CREATE OR REPLACE PROCEDURE pay_order(p_order_id INTEGER, p_method VARCHAR)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    o orders%ROWTYPE;
BEGIN
    SELECT * INTO o FROM orders WHERE order_id = p_order_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Commande % introuvable', p_order_id;
    END IF;
    IF app_customer() IS DISTINCT FROM o.customer_id THEN
        RAISE EXCEPTION 'Accès refusé : cette commande ne vous appartient pas';
    END IF;
    IF o.status <> 'pending' THEN
        RAISE EXCEPTION 'Commande % non payable (statut %)', p_order_id, o.status;
    END IF;

    INSERT INTO payment (order_id, amount, method) VALUES (p_order_id, o.total, p_method);
    UPDATE orders SET status = 'paid' WHERE order_id = p_order_id;
END;
$$;

-- Annulation par le client : remboursement ; le trigger remet le stock et le coupon
CREATE OR REPLACE PROCEDURE cancel_order(p_order_id INTEGER)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    o orders%ROWTYPE;
BEGIN
    SELECT * INTO o FROM orders WHERE order_id = p_order_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Commande % introuvable', p_order_id;
    END IF;
    IF app_customer() IS DISTINCT FROM o.customer_id THEN
        RAISE EXCEPTION 'Accès refusé : cette commande ne vous appartient pas';
    END IF;
    IF o.status NOT IN ('pending','paid') THEN
        RAISE EXCEPTION 'Commande % déjà expédiée : annulation impossible', p_order_id;
    END IF;

    UPDATE payment SET status = 'refunded' WHERE order_id = p_order_id;
    UPDATE orders  SET status = 'cancelled' WHERE order_id = p_order_id;
END;
$$;

-- Expédition (logistique : rôle app_admin) — crée le colis et son numéro de suivi
CREATE OR REPLACE PROCEDURE ship_order(p_order_id INTEGER, p_carrier VARCHAR)
LANGUAGE plpgsql
AS $$
DECLARE
    v_status VARCHAR(12);
BEGIN
    SELECT status INTO v_status FROM orders WHERE order_id = p_order_id FOR UPDATE;
    IF v_status IS DISTINCT FROM 'paid' THEN
        RAISE EXCEPTION 'Commande % non expédiable (statut %)', p_order_id, v_status;
    END IF;
    INSERT INTO shipment (order_id, carrier, tracking_code)
    VALUES (p_order_id, p_carrier,
            upper(left(replace(p_carrier, ' ', ''), 3)) || lpad(p_order_id::text, 10, '0'));
    UPDATE orders SET status = 'shipped' WHERE order_id = p_order_id;
END;
$$;

-- Confirmation de livraison (rôle app_admin)
CREATE OR REPLACE PROCEDURE confirm_delivery(p_order_id INTEGER)
LANGUAGE plpgsql
AS $$
BEGIN
    UPDATE shipment SET delivered_at = CURRENT_TIMESTAMP
    WHERE order_id = p_order_id AND delivered_at IS NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Commande % : aucune expédition en cours', p_order_id;
    END IF;
    UPDATE orders SET status = 'delivered' WHERE order_id = p_order_id;
END;
$$;

-- Inscription d'un client (la RLS interdit l'INSERT direct dans customer)
CREATE OR REPLACE PROCEDURE register_customer(
    p_first_name VARCHAR,
    p_last_name  VARCHAR,
    p_email      VARCHAR,
    p_phone      VARCHAR DEFAULT NULL,
    p_address    address_type DEFAULT NULL,
    INOUT p_customer_id INTEGER DEFAULT NULL
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    IF p_email IS NULL OR p_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
        RAISE EXCEPTION 'Adresse e-mail invalide : %', p_email;
    END IF;
    IF coalesce(trim(p_first_name), '') = '' OR coalesce(trim(p_last_name), '') = '' THEN
        RAISE EXCEPTION 'Nom et prénom obligatoires';
    END IF;
    INSERT INTO customer (first_name, last_name, email, phone, address)
    VALUES (initcap(trim(p_first_name)), upper(trim(p_last_name)), lower(trim(p_email)),
            p_phone, p_address)
    RETURNING customer_id INTO p_customer_id;
END;
$$;
