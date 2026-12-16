-- Version NAÏVE (à ne jamais utiliser) : lit le stock et le compteur du coupon SANS verrou,
-- laisse une fenêtre de 2 s, puis écrit des valeurs calculées à partir de lectures périmées.
-- Elle sert uniquement à reproduire l'anomalie LOST UPDATE dans demo/concurrency_demo.sh.
CREATE OR REPLACE PROCEDURE place_order_unsafe(
    p_customer_id INTEGER, p_product_id INTEGER, p_coupon_code VARCHAR)
LANGUAGE plpgsql
AS $$
DECLARE
    v_stock  INTEGER;
    v_price  NUMERIC(10,2);
    v_used   INTEGER;
    v_max    INTEGER;
    v_cid    INTEGER;
    v_order  INTEGER;
BEGIN
    SELECT stock_quantity, price INTO v_stock, v_price
    FROM product WHERE product_id = p_product_id;                 -- lecture sans verrou
    SELECT coupon_id, used_count, max_uses INTO v_cid, v_used, v_max
    FROM coupon WHERE code = p_coupon_code;                        -- lecture sans verrou

    IF v_stock < 1 THEN RAISE EXCEPTION 'Stock insuffisant'; END IF;
    IF v_used >= v_max THEN RAISE EXCEPTION 'Coupon épuisé'; END IF;

    PERFORM pg_sleep(2);                                           -- fenêtre de course

    UPDATE product SET stock_quantity = v_stock - 1 WHERE product_id = p_product_id;  -- valeur périmée
    UPDATE coupon  SET used_count = v_used + 1      WHERE coupon_id = v_cid;          -- valeur périmée

    INSERT INTO orders (customer_id, ship_wilaya, coupon_id) VALUES (p_customer_id, 25, v_cid)
    RETURNING order_id INTO v_order;
    INSERT INTO order_items (order_id, product_id, quantity, unit_price)
    VALUES (v_order, p_product_id, 1, v_price);
END;
$$;
