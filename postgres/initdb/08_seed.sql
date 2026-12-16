-- =====================================================================
-- SouqDZ — 08 : données
-- Données de référence écrites à la main + entités générées de façon DÉTERMINISTE
-- (mêmes formules dans mongodb/01_catalog.js : le catalogue MongoDB décrit les mêmes produits).
-- =====================================================================

-- ----- 58 wilayas (référence) : tarif et délai selon la zone (Nord / Hauts-Plateaux / Sud)
INSERT INTO wilaya (wilaya_code, name, delivery_fee, delivery_days)
SELECT code, name,
       CASE WHEN code IN (1,8,11,30,32,33,37,39,45,47,49,50,51,52,53,54,55,56,57,58) THEN 900
            WHEN code IN (3,5,12,14,17,20,28,38,40) THEN 600
            WHEN code = 25 THEN 300                      -- entrepôt de la plateforme : Constantine
            ELSE 450 END,
       CASE WHEN code IN (1,8,11,30,32,33,37,39,45,47,49,50,51,52,53,54,55,56,57,58) THEN 7
            WHEN code IN (3,5,12,14,17,20,28,38,40) THEN 4
            WHEN code = 25 THEN 1
            ELSE 3 END
FROM unnest(ARRAY[
  'Adrar','Chlef','Laghouat','Oum El Bouaghi','Batna','Béjaïa','Biskra','Béchar','Blida','Bouira',
  'Tamanrasset','Tébessa','Tlemcen','Tiaret','Tizi Ouzou','Alger','Djelfa','Jijel','Sétif','Saïda',
  'Skikda','Sidi Bel Abbès','Annaba','Guelma','Constantine','Médéa','Mostaganem','M''Sila','Mascara','Ouargla',
  'Oran','El Bayadh','Illizi','Bordj Bou Arréridj','Boumerdès','El Tarf','Tindouf','Tissemsilt','El Oued','Khenchela',
  'Souk Ahras','Tipaza','Mila','Aïn Defla','Naâma','Aïn Témouchent','Ghardaïa','Relizane','Timimoun','Bordj Badji Mokhtar',
  'Ouled Djellal','Béni Abbès','In Salah','In Guezzam','Touggourt','Djanet','El M''Ghair','El Meniaa'
]) WITH ORDINALITY AS t(name, code);

-- ----- 15 catégories
INSERT INTO category (name, description) VALUES
  ('Téléphonie',        'Smartphones, tablettes et accessoires'),
  ('Informatique',      'Ordinateurs portables, périphériques'),
  ('Électroménager',    'Climatisation, cuisson, lavage'),
  ('Mode femme',        'Robes, djellabas, accessoires'),
  ('Mode homme',        'Chemises, kachabias, accessoires'),
  ('Chaussures',        'Baskets, sandales, chaussures de ville'),
  ('Beauté & parfums',  'Parfums, soins, cosmétiques'),
  ('Maison & cuisine',  'Ustensiles, cocottes, linge de maison'),
  ('Sport & loisirs',   'Raquettes, fitness, camping'),
  ('Bébé & jouets',     'Poussettes, jeux d''éveil'),
  ('Livres & scolaire', 'Manuels, parascolaire, romans'),
  ('Auto & moto',       'Casques, accessoires, entretien'),
  ('Épicerie fine',     'Huile d''olive, dattes, miel'),
  ('Artisanat',         'Tapis, poterie, dinanderie'),
  ('Bricolage',         'Outillage électroportatif');

-- ----- 80 vendeurs
INSERT INTO seller (shop_name, email, wilaya_code, commission_rate, joined_at)
SELECT (ARRAY['Souk','Dar','Bazar','Maison','Atelier'])[1 + s % 5] || ' '
         || (ARRAY['El Bahia','Cirta','El Djazair','Hodna','Saoura','Tassili','Djurdjura','Aurès'])[1 + s % 8]
         || ' ' || s,
       'vendeur' || s || '@souqdz.dz',
       (ARRAY[16,31,25,9,23,19,5,13])[1 + s % 8],
       5 + (s % 4) * 2.5,
       TIMESTAMP '2024-06-01' + (s * 5) * INTERVAL '1 day'
FROM generate_series(1, 80) AS s;

-- ----- 8 000 clients (adresse composite)
INSERT INTO customer (first_name, last_name, email, phone, address, created_at)
SELECT (ARRAY['Amine','Sarah','Yacine','Amina','Karim','Lina','Mehdi','Nour','Rania','Walid','Imene','Anis','Meriem','Riad','Chaima','Fares'])[1 + i % 16],
       (ARRAY['BENALI','HADDAD','BOUZID','MANSOURI','CHERIF','SAADI','KHELIFI','MEZIANE','BOUDIAF','LARBI','ZERROUKI','BELKACEM','HAMIDI','TOUATI'])[1 + (i * 7) % 14],
       'client' || i || '@souqdz.dz',
       '05' || lpad(i::text, 8, '0'),
       ROW('Rue ' || (1 + i % 150) || ', cité ' || (1 + i % 40),
           'Commune ' || (1 + i % 25),
           1 + (i * 7) % 58,
           lpad(((1 + (i * 7) % 58) * 1000)::text, 5, '0'))::address_type,
       TIMESTAMP '2024-03-01' + (i % 650) * INTERVAL '1 day'
FROM generate_series(1, 8000) AS i;

-- ----- 25 000 produits : tableau (tags), JSONB (attributs par famille), composite (colis)
INSERT INTO product (seller_id, category_id, sku, name, description, price, stock_quantity,
                     tags, attributes, package, created_at)
SELECT
    1 + i % 80,
    cat,
    'SDZ-' || lpad(i::text, 6, '0'),
    (ARRAY['Smartphone','Laptop','Climatiseur','Robe','Chemise','Baskets','Parfum','Cocotte',
           'Raquette','Poussette','Manuel','Casque moto','Huile d''olive','Tapis berbère','Perceuse'])[cat]
      || ' ' || (ARRAY['Pro','Ultra','Classic','Smart','Eco','Max','Lite','Premium'])[1 + i % 8] || ' ' || i,
    'Article ' || i || ' vendu sur SouqDZ',
    (50000 + (i * 7919) % 9950000) / 100.0,
    5 + (i * 13) % 120,
    ARRAY[(ARRAY['nouveau','promo','populaire','made-in-dz','garantie','livraison-gratuite','best-seller','import','eco','premium'])[1 + i % 10],
          (ARRAY['nouveau','promo','populaire','made-in-dz','garantie','livraison-gratuite','best-seller','import','eco','premium'])[1 + (i * 3 + 1) % 10]]
      || CASE WHEN i % 125 = 0 THEN ARRAY['edition-limitee'] ELSE ARRAY[]::TEXT[] END,
    CASE
      WHEN cat <= 3 THEN jsonb_build_object(
            'brand', (ARRAY['Condor','Samsung','Iris','Xiaomi','Lenovo','Brandt'])[1 + i % 6],
            'warranty_months', 6 * (1 + i % 4),
            'color', (ARRAY['noir','blanc','bleu','rouge','vert','gris'])[1 + i % 6])
      WHEN cat <= 6 THEN jsonb_build_object(
            'material', (ARRAY['coton','lin','cuir','polyester'])[1 + i % 4],
            'color', (ARRAY['noir','blanc','bleu','rouge','vert','gris'])[1 + i % 6],
            'made_in', (ARRAY['Algérie','Turquie','Chine'])[1 + i % 3])
      WHEN cat <= 10 THEN jsonb_build_object(
            'origin', (ARRAY['Algérie','Turquie','Chine'])[1 + i % 3],
            'material', (ARRAY['bois','inox','céramique','plastique'])[1 + i % 4])
      ELSE jsonb_build_object(
            'origin', (ARRAY['Algérie','Turquie','Chine'])[1 + i % 3],
            'handmade', (i % 5 = 0))
    END,
    ROW(10 + i % 50, 10 + i % 40, 5 + i % 30, 0.2 + (i % 50) / 10.0)::dimensions_type,
    TIMESTAMP '2025-01-01' + (i % 500) * INTERVAL '1 day'
FROM (SELECT i, 1 + (i - 1) % 15 AS cat FROM generate_series(1, 25000) AS i) AS g;

-- ----- Coupons (référence) — FLASH50 n'a qu'UNE utilisation : il sert à la démo de concurrence
INSERT INTO coupon (code, discount_percent, max_discount, max_uses, valid_from, valid_to) VALUES
  ('BIENVENUE10', 10, 1500, 100000, '2025-01-01', '2027-12-31'),
  ('RAMADAN20',   20, 4000,   5000, '2026-01-01', '2027-12-31'),
  ('AID15',       15, 3000,   2000, '2026-01-01', '2027-12-31'),
  ('CIRTA25',     25, 5000,    500, '2026-01-01', '2027-06-30'),
  ('FLASH50',     50, 10000,     1, '2026-01-01', '2027-12-31'),
  ('ETE2025',     10, 1000,   3000, '2025-06-01', '2025-09-30');    -- expiré
INSERT INTO coupon (code, discount_percent, max_discount, max_uses, valid_from, valid_to)
SELECT 'PROMO' || lpad(k::text, 3, '0'), 5 + (k % 6) * 5, 2000, 100 * k, '2026-01-01', '2027-12-31'
FROM generate_series(1, 24) AS k;

-- ----- Avis « historiques » importés (0 à 5 par produit) :
-- le trigger d'achat vérifié est suspendu pendant cet import, puis réactivé.
ALTER TABLE review DISABLE TRIGGER trg_review_verified;
INSERT INTO review (customer_id, product_id, rating, comment, created_at)
SELECT c, p, rt,
       (ARRAY['Très déçu','Pas terrible','Correct','Bon produit','Excellent, je recommande'])[rt],
       DATE '2025-01-01' + ((p * 13 + k * 7) % 600)
FROM (SELECT p, k,
             ((p * 31 + k * 17) % 8000) + 1 AS c,
             (ARRAY[5,4,5,3,4,2,5,1,4,5])[1 + (p + 3 * k) % 10] AS rt
      FROM generate_series(1, 25000) AS p
      CROSS JOIN generate_series(0, 4) AS k
      WHERE k < p % 6) AS t;
ALTER TABLE review ENABLE TRIGGER trg_review_verified;

-- ----- Listes de souhaits
INSERT INTO wishlist (customer_id, product_id)
SELECT c, ((c * 97 + j * 1009) % 25000) + 1
FROM generate_series(1, 50) AS c CROSS JOIN generate_series(1, 4) AS j;

-- ----- Scénario de démonstration : tout passe par les procédures (triggers exercés)
SET app.customer_id = '1';
CALL place_order(1, ARRAY[ROW(1,1)::cart_line, ROW(2,2)::cart_line], 25::SMALLINT, NULL, NULL);   -- commande 1
CALL pay_order(1, 'edahabia');
CALL ship_order(1, 'Yalidine');
CALL confirm_delivery(1);
INSERT INTO review (customer_id, product_id, rating, comment)
VALUES (1, 1, 5, 'Reçu en 24 h à Constantine, conforme');           -- accepté : achat vérifié

SET app.customer_id = '2';
CALL place_order(2, ARRAY[ROW(30,1)::cart_line], 16::SMALLINT, 'bienvenue10', NULL);              -- commande 2 (coupon)
CALL pay_order(2, 'cib');
CALL ship_order(2, 'ZR Express');

SET app.customer_id = '3';
CALL place_order(3, ARRAY[ROW(4,1)::cart_line, ROW(5,1)::cart_line, ROW(4,1)::cart_line], 11::SMALLINT, NULL, NULL); -- commande 3 (doublon fusionné)
CALL pay_order(3, 'cash_on_delivery');
CALL cancel_order(3);                    -- remboursement + remise en stock

SET app.customer_id = '4';
CALL place_order(4, ARRAY[ROW(8,1)::cart_line], 31::SMALLINT, 'AID15', NULL);                     -- commande 4 (reste en attente)
RESET app.customer_id;

-- Changement de prix par un vendeur -> price_event
UPDATE product SET price = ROUND(price * 0.85, 2) WHERE product_id IN (10, 11);

REFRESH MATERIALIZED VIEW mv_revenue_by_wilaya_month;
ANALYZE;
