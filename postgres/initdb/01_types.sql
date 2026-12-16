-- =====================================================================
-- SouqDZ — 01 : types composites (créés avant les tables qui les utilisent)
-- =====================================================================

-- Adresse de livraison d'un client (colonne composite customer.address).
-- La wilaya est un code (1..58) : c'est elle qui détermine les frais de livraison.
CREATE TYPE address_type AS (
    street       VARCHAR(120),
    commune      VARCHAR(60),
    wilaya_code  SMALLINT,
    postal_code  CHAR(5)
);

-- Colis d'un produit (colonne composite product.package) : dimensions + poids,
-- quatre valeurs toujours lues ensemble par le transporteur.
CREATE TYPE dimensions_type AS (
    length_cm  NUMERIC(6,1),
    width_cm   NUMERIC(6,1),
    height_cm  NUMERIC(6,1),
    weight_kg  NUMERIC(6,2)
);

-- Ligne de panier envoyée à place_order sous forme de tableau cart_line[] :
-- le panier vit côté application, il n'est matérialisé en base qu'au moment de la commande.
CREATE TYPE cart_line AS (
    product_id INTEGER,
    quantity   INTEGER
);
