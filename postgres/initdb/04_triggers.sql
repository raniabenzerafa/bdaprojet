-- =====================================================================
-- SouqDZ — 04 : triggers
-- Les fonctions qui écrivent dans des tables interdites aux rôles applicatifs
-- (orders, product, journal) sont SECURITY DEFINER avec un search_path fixe.
-- =====================================================================

-- T1. Montants de la commande maintenus à chaque changement de ligne
CREATE OR REPLACE FUNCTION trg_fn_order_items_changed()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    IF TG_OP IN ('UPDATE','DELETE') THEN
        PERFORM recalc_order_amounts(OLD.order_id);
    END IF;
    IF TG_OP IN ('INSERT','UPDATE')
       AND (TG_OP = 'INSERT' OR NEW.order_id IS DISTINCT FROM OLD.order_id) THEN
        PERFORM recalc_order_amounts(NEW.order_id);
    END IF;
    RETURN NULL;
END;
$$;

CREATE TRIGGER trg_order_items_amounts
AFTER INSERT OR UPDATE OR DELETE ON order_items
FOR EACH ROW EXECUTE FUNCTION trg_fn_order_items_changed();

-- T2. Machine à états de la commande (BEFORE : refuse la mise à jour)
--   pending -> paid | cancelled ; paid -> shipped | cancelled ; shipped -> delivered
--   paid exige un paiement, shipped une expédition, delivered une date de livraison.
CREATE OR REPLACE FUNCTION trg_fn_order_status_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    IF NOT (   (OLD.status = 'pending' AND NEW.status IN ('paid','cancelled'))
            OR (OLD.status = 'paid'    AND NEW.status IN ('shipped','cancelled'))
            OR (OLD.status = 'shipped' AND NEW.status = 'delivered')) THEN
        RAISE EXCEPTION 'Transition interdite pour la commande % : % -> %',
                        OLD.order_id, OLD.status, NEW.status;
    END IF;

    IF NEW.status = 'paid' AND NOT EXISTS
         (SELECT 1 FROM payment WHERE order_id = NEW.order_id AND status = 'completed') THEN
        RAISE EXCEPTION 'Commande % : aucun paiement enregistré', NEW.order_id;
    ELSIF NEW.status = 'shipped' AND NOT EXISTS
         (SELECT 1 FROM shipment WHERE order_id = NEW.order_id) THEN
        RAISE EXCEPTION 'Commande % : aucune expédition enregistrée', NEW.order_id;
    ELSIF NEW.status = 'delivered' AND NOT EXISTS
         (SELECT 1 FROM shipment WHERE order_id = NEW.order_id AND delivered_at IS NOT NULL) THEN
        RAISE EXCEPTION 'Commande % : livraison non confirmée', NEW.order_id;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_order_status_guard
BEFORE UPDATE OF status ON orders
FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status)
EXECUTE FUNCTION trg_fn_order_status_guard();

-- T3. Journal des changements de statut (table fille order_event)
CREATE OR REPLACE FUNCTION trg_fn_order_status_log()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    INSERT INTO order_event (order_id, from_status, to_status, note)
    VALUES (NEW.order_id, OLD.status, NEW.status, 'total = ' || NEW.total || ' DA');
    RETURN NULL;
END;
$$;

CREATE TRIGGER trg_order_status_log
AFTER UPDATE OF status ON orders
FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status)
EXECUTE FUNCTION trg_fn_order_status_log();

-- T4. Annulation : remise en stock + libération de l'utilisation du coupon
CREATE OR REPLACE FUNCTION trg_fn_order_cancelled()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    UPDATE product p
    SET stock_quantity = p.stock_quantity + oi.quantity
    FROM order_items oi
    WHERE oi.order_id = NEW.order_id AND p.product_id = oi.product_id;

    IF NEW.coupon_id IS NOT NULL THEN
        UPDATE coupon SET used_count = used_count - 1 WHERE coupon_id = NEW.coupon_id;
    END IF;
    RETURN NULL;
END;
$$;

CREATE TRIGGER trg_order_cancelled
AFTER UPDATE OF status ON orders
FOR EACH ROW WHEN (NEW.status = 'cancelled' AND OLD.status <> 'cancelled')
EXECUTE FUNCTION trg_fn_order_cancelled();

-- T5. Historique des prix (table fille price_event) — un vendeur qui change son prix laisse une trace
CREATE OR REPLACE FUNCTION trg_fn_price_history()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    INSERT INTO price_event (product_id, old_price, new_price, note)
    VALUES (NEW.product_id, OLD.price, NEW.price,
            CASE WHEN NEW.price < OLD.price THEN 'baisse' ELSE 'hausse' END
            || ' de ' || ROUND(ABS(NEW.price - OLD.price) * 100 / OLD.price, 1) || ' %');
    RETURN NULL;
END;
$$;

CREATE TRIGGER trg_price_history
AFTER UPDATE OF price ON product
FOR EACH ROW WHEN (OLD.price IS DISTINCT FROM NEW.price)
EXECUTE FUNCTION trg_fn_price_history();

-- T6. Un avis n'est accepté que si le client a reçu le produit (achat vérifié)
CREATE OR REPLACE FUNCTION trg_fn_review_verified()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM orders o
        JOIN order_items oi ON oi.order_id = o.order_id
        WHERE o.customer_id = NEW.customer_id
          AND oi.product_id = NEW.product_id
          AND o.status = 'delivered') THEN
        RAISE EXCEPTION 'Avis refusé : le client % n''a pas reçu le produit %',
                        NEW.customer_id, NEW.product_id;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_review_verified
BEFORE INSERT ON review
FOR EACH ROW EXECUTE FUNCTION trg_fn_review_verified();

-- T7. Le montant payé doit être égal au total de la commande
CREATE OR REPLACE FUNCTION trg_fn_payment_amount()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_total NUMERIC(12,2);
BEGIN
    SELECT total INTO v_total FROM orders WHERE order_id = NEW.order_id;
    IF v_total IS NULL OR NEW.amount <> v_total THEN
        RAISE EXCEPTION 'Paiement de % DA refusé : le total de la commande est % DA',
                        NEW.amount, v_total;
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_payment_amount
BEFORE INSERT ON payment
FOR EACH ROW EXECUTE FUNCTION trg_fn_payment_amount();
