-- =====================================================================
-- SouqDZ — 02 : schéma (12 tables métier + hiérarchie d'héritage du journal)
-- =====================================================================

-- 1. WILAYA : table de référence (58 wilayas) — frais et délai de livraison
CREATE TABLE wilaya (
    wilaya_code    SMALLINT PRIMARY KEY CHECK (wilaya_code BETWEEN 1 AND 58),
    name           VARCHAR(50) NOT NULL UNIQUE,
    delivery_fee   NUMERIC(8,2) NOT NULL CHECK (delivery_fee >= 0),
    delivery_days  SMALLINT NOT NULL CHECK (delivery_days BETWEEN 1 AND 15)
);

-- 2. CATEGORY
CREATE TABLE category (
    category_id  SERIAL PRIMARY KEY,
    name         VARCHAR(80) NOT NULL UNIQUE,
    description  TEXT
);

-- 3. SELLER : vendeurs de la place de marché
CREATE TABLE seller (
    seller_id        SERIAL PRIMARY KEY,
    shop_name        VARCHAR(100) NOT NULL UNIQUE,
    email            VARCHAR(120) NOT NULL UNIQUE,
    wilaya_code      SMALLINT NOT NULL REFERENCES wilaya(wilaya_code),
    commission_rate  NUMERIC(4,2) NOT NULL DEFAULT 8.00
                     CHECK (commission_rate BETWEEN 0 AND 30),
    joined_at        TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- 4. CUSTOMER
CREATE TABLE customer (
    customer_id  SERIAL PRIMARY KEY,
    first_name   VARCHAR(50) NOT NULL,
    last_name    VARCHAR(50) NOT NULL,
    email        VARCHAR(120) NOT NULL UNIQUE,
    phone        VARCHAR(10) UNIQUE CHECK (phone ~ '^0[5-7][0-9]{8}$'),
    address      address_type,
    created_at   TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CHECK ((address).wilaya_code IS NULL OR (address).wilaya_code BETWEEN 1 AND 58)
);

-- 5. PRODUCT : tags = tableau, attributes = JSONB (attributs propres à la catégorie),
--    package = composite (colis)
CREATE TABLE product (
    product_id      SERIAL PRIMARY KEY,
    seller_id       INTEGER NOT NULL REFERENCES seller(seller_id),
    category_id     INTEGER NOT NULL REFERENCES category(category_id),
    sku             VARCHAR(20) NOT NULL UNIQUE,
    name            VARCHAR(150) NOT NULL,
    description     TEXT,
    price           NUMERIC(10,2) NOT NULL CHECK (price > 0),
    stock_quantity  INTEGER NOT NULL DEFAULT 0 CHECK (stock_quantity >= 0),
    tags            TEXT[] NOT NULL DEFAULT '{}',
    attributes      JSONB NOT NULL DEFAULT '{}',
    package         dimensions_type,
    is_active       BOOLEAN NOT NULL DEFAULT TRUE,
    created_at      TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- 6. COUPON : code promo à nombre d'utilisations limité (ressource partagée -> concurrence)
CREATE TABLE coupon (
    coupon_id         SERIAL PRIMARY KEY,
    code              VARCHAR(20) NOT NULL UNIQUE CHECK (code = upper(code)),
    discount_percent  SMALLINT NOT NULL CHECK (discount_percent BETWEEN 5 AND 50),
    max_discount      NUMERIC(10,2) NOT NULL CHECK (max_discount > 0),
    max_uses          INTEGER NOT NULL CHECK (max_uses > 0),
    used_count        INTEGER NOT NULL DEFAULT 0,
    valid_from        DATE NOT NULL,
    valid_to          DATE NOT NULL,
    CHECK (used_count BETWEEN 0 AND max_uses),
    CHECK (valid_to > valid_from)
);

-- 7. ORDERS : total = colonne GÉNÉRÉE (sous-total + livraison - remise)
CREATE TABLE orders (
    order_id      SERIAL PRIMARY KEY,
    customer_id   INTEGER NOT NULL REFERENCES customer(customer_id),
    ship_wilaya   SMALLINT NOT NULL REFERENCES wilaya(wilaya_code),
    coupon_id     INTEGER REFERENCES coupon(coupon_id),
    order_date    TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    status        VARCHAR(12) NOT NULL DEFAULT 'pending'
                  CHECK (status IN ('pending','paid','shipped','delivered','cancelled')),
    subtotal      NUMERIC(12,2) NOT NULL DEFAULT 0 CHECK (subtotal >= 0),
    shipping_fee  NUMERIC(8,2)  NOT NULL DEFAULT 0 CHECK (shipping_fee >= 0),
    discount      NUMERIC(10,2) NOT NULL DEFAULT 0 CHECK (discount >= 0),
    total         NUMERIC(12,2) GENERATED ALWAYS AS (subtotal + shipping_fee - discount) STORED,
    metadata      JSONB NOT NULL DEFAULT '{}',   -- canal, appareil, campagne marketing
    CHECK (discount <= subtotal)
);

-- 8. ORDER_ITEMS : clé primaire composée (une ligne par produit et par commande)
CREATE TABLE order_items (
    order_id    INTEGER NOT NULL REFERENCES orders(order_id),
    product_id  INTEGER NOT NULL REFERENCES product(product_id),
    quantity    INTEGER NOT NULL CHECK (quantity BETWEEN 1 AND 20),
    unit_price  NUMERIC(10,2) NOT NULL CHECK (unit_price > 0),
    PRIMARY KEY (order_id, product_id)
);

-- 9. PAYMENT : moyens de paiement algériens
CREATE TABLE payment (
    payment_id  SERIAL PRIMARY KEY,
    order_id    INTEGER NOT NULL UNIQUE REFERENCES orders(order_id),
    amount      NUMERIC(12,2) NOT NULL CHECK (amount > 0),
    method      VARCHAR(20) NOT NULL CHECK (method IN ('cib','edahabia','cash_on_delivery')),
    status      VARCHAR(12) NOT NULL DEFAULT 'completed'
                CHECK (status IN ('completed','refunded')),
    paid_at     TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- 10. SHIPMENT : expédition d'une commande (une par commande)
CREATE TABLE shipment (
    shipment_id    SERIAL PRIMARY KEY,
    order_id       INTEGER NOT NULL UNIQUE REFERENCES orders(order_id),
    carrier        VARCHAR(20) NOT NULL CHECK (carrier IN ('Yalidine','ZR Express','Algerie Poste')),
    tracking_code  VARCHAR(20) NOT NULL UNIQUE,
    shipped_at     TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    delivered_at   TIMESTAMP,
    CHECK (delivered_at IS NULL OR delivered_at >= shipped_at)
);

-- 11. REVIEW : un avis par client et par produit (clé composée)
CREATE TABLE review (
    customer_id  INTEGER NOT NULL REFERENCES customer(customer_id),
    product_id   INTEGER NOT NULL REFERENCES product(product_id),
    rating       SMALLINT NOT NULL CHECK (rating BETWEEN 1 AND 5),
    comment      TEXT,
    created_at   TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (customer_id, product_id)
);

-- 12. WISHLIST : liste de souhaits (association N-N client/produit)
CREATE TABLE wishlist (
    customer_id  INTEGER NOT NULL REFERENCES customer(customer_id),
    product_id   INTEGER NOT NULL REFERENCES product(product_id),
    added_at     TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (customer_id, product_id)
);

-- 13–15. JOURNAL D'ÉVÉNEMENTS : HÉRITAGE (1 parent + 2 filles)
-- SELECT * FROM event_log        -> parent + filles (vue unifiée de l'historique)
-- SELECT * FROM ONLY event_log   -> parent seul
-- Les PK ne sont pas héritées : elles sont redéclarées sur chaque fille.
-- actor = SESSION_USER (compte réellement connecté, même dans un trigger SECURITY DEFINER).
CREATE TABLE event_log (
    event_id     BIGSERIAL PRIMARY KEY,
    occurred_at  TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    actor        VARCHAR(63) NOT NULL DEFAULT SESSION_USER,
    note         TEXT
);

CREATE TABLE order_event (
    order_id     INTEGER NOT NULL,
    from_status  VARCHAR(12),
    to_status    VARCHAR(12) NOT NULL,
    PRIMARY KEY (event_id)
) INHERITS (event_log);

CREATE TABLE price_event (
    product_id  INTEGER NOT NULL,
    old_price   NUMERIC(10,2) NOT NULL,
    new_price   NUMERIC(10,2) NOT NULL,
    PRIMARY KEY (event_id)
) INHERITS (event_log);

-- Index sur les clés étrangères utilisées par les politiques RLS et les jointures courantes
CREATE INDEX idx_product_seller   ON product (seller_id);
CREATE INDEX idx_orders_customer  ON orders (customer_id);
