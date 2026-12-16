# SouqDZ — Polyglot Persistence Capstone

**Module :** Bases de données avancées (UEF11) — Université Constantine 2 — 2026/2027  
**Projet :** place de marché algérienne multi-vendeurs (PostgreSQL objet-relationnel + MongoDB)  
**Équipe :** *— [Benzerafa Rania Halima ] — [Mouellef Nada]*

---

## 1. Domaine et architecture

SouqDZ met en relation des **vendeurs** installés dans plusieurs wilayas et des **clients** de tout le pays. Un client consulte le **catalogue**, place une **commande** (éventuellement avec un **coupon**), la **paie** (CIB, Edahabia ou paiement à la livraison) ; la plateforme l'**expédie** via un transporteur (Yalidine, ZR Express, Algérie Poste) vers la **wilaya** de livraison, dont dépendent les frais et le délai. Après réception, le client peut laisser un **avis vérifié**. Chaque vendeur gère ses produits et suit ses ventes.

Ces activités n'ont pas le même profil, d'où une persistance polyglotte :

| Charge de travail | Caractéristiques | Moteur |
|---|---|---|
| Commandes, stock, coupons, paiements, expéditions | transactions courtes, intégrité forte, ressources disputées (stock, utilisations de coupon) | **PostgreSQL** |
| Navigation dans le catalogue | lectures massives, fiches hétérogènes (déclinaisons qui changent selon la famille), résumé d'avis | **MongoDB** |

```mermaid
flowchart LR
    APP[Application SouqDZ] -->|transactions| PG[(PostgreSQL 18<br/>cœur objet-relationnel)]
    APP -->|navigation catalogue| MG[(MongoDB 8<br/>souqdz.catalog)]
    PG -. mêmes product_id, sku, prix, avis .-> MG
```

PostgreSQL est la **source de vérité** (prix, stock, commandes). MongoDB est un **modèle de lecture** dérivé du même domaine : les deux côtés sont générés par les mêmes formules déterministes (`postgres/initdb/08_seed.sql` et `mongodb/01_catalog.js`). Les prix des produits 10 et 11 diffèrent, car le scénario de démonstration les modifie dans PostgreSQL : la valeur vivante appartient à PostgreSQL.

## 2. Modèle de données

```mermaid
erDiagram
    WILAYA ||--o{ SELLER : "héberge"
    WILAYA ||--o{ ORDERS : "livrée en"
    CATEGORY ||--o{ PRODUCT : "classe"
    SELLER ||--o{ PRODUCT : "vend"
    CUSTOMER ||--o{ ORDERS : "passe"
    COUPON |o--o{ ORDERS : "réduit"
    ORDERS ||--|{ ORDER_ITEMS : "contient"
    PRODUCT ||--o{ ORDER_ITEMS : "est commandé"
    ORDERS ||--o| PAYMENT : "réglée par"
    ORDERS ||--o| SHIPMENT : "expédiée par"
    CUSTOMER ||--o{ REVIEW : "écrit"
    PRODUCT ||--o{ REVIEW : "reçoit"
    CUSTOMER ||--o{ WISHLIST : "souhaite"
    PRODUCT ||--o{ WISHLIST : "est souhaité"
    EVENT_LOG ||--o{ ORDER_EVENT : "parent de"
    EVENT_LOG ||--o{ PRICE_EVENT : "parent de"
```

**15 tables** : 12 tables métier (`wilaya`, `category`, `seller`, `customer`, `product`, `coupon`, `orders`, `order_items`, `payment`, `shipment`, `review`, `wishlist`) et la hiérarchie du journal (`event_log` et ses deux filles).

### 2.1 Troisième forme normale et contraintes

- Chaque table a sa clé primaire ; les associations utilisent des **clés composées** naturelles : `order_items (order_id, product_id)`, `review (customer_id, product_id)` (un avis par client et par produit), `wishlist (customer_id, product_id)`. Les attributs non-clés dépendent de toute la clé et de rien d'autre : le tarif de livraison est dans `wilaya` et non recopié dans le client ou le vendeur ; le nom de catégorie est dans `category`.
- **Écarts assumés et maîtrisés** : (1) `order_items.unit_price` fige le prix **au moment de l'achat** — c'est une donnée historique, pas une redondance ; (2) `orders.subtotal / shipping_fee / discount` sont dérivés des lignes, mais maintenus **uniquement** par trigger ; (3) `orders.total` est une **colonne générée** (`subtotal + shipping_fee − discount`, `GENERATED ALWAYS … STORED`) : elle ne peut jamais être incohérente ni écrite à la main.
- Contraintes `CHECK` significatives : code wilaya entre 1 et 58 ; téléphone algérien `^0[5-7][0-9]{8}$` ; commission vendeur 0–30 % ; prix > 0 ; stock ≥ 0 ; quantité 1–20 ; note 1–5 ; coupon : remise 5–50 %, `used_count BETWEEN 0 AND max_uses`, `valid_to > valid_from`, code en majuscules ; commande : `discount <= subtotal` ; expédition : `delivered_at >= shipped_at` ; listes fermées pour statuts, moyens de paiement et transporteurs.
- `UNIQUE` : e-mails, téléphone, `sku`, nom de boutique, code coupon, numéro de suivi, `payment.order_id` et `shipment.order_id` (un seul paiement et une seule expédition par commande).

### 2.2 Fonctionnalités objet-relationnelles (chapitre 3)

| Fonctionnalité | Où | Pourquoi ici |
|---|---|---|
| Composite `address_type` (rue, commune, wilaya, code postal) | `customer.address` | groupe de champs toujours manipulés ensemble ; on interroge `(address).wilaya_code` directement et un `CHECK` porte sur ce sous-champ |
| Composite `dimensions_type` (L, l, h, poids) | `product.package` | le transporteur lit toujours les 4 valeurs ensemble |
| Composite `cart_line` + tableau `cart_line[]` | paramètre de `place_order` | le panier vit côté application ; il est envoyé en **un seul appel** comme une collection de (produit, quantité) |
| Tableau `TEXT[]` | `product.tags` | étiquettes multiples, interrogeables avec `@>` / `&&` |
| `JSONB` | `product.attributes`, `orders.metadata` | attributs propres à chaque famille ; métadonnées marketing (canal, appareil, campagne) — indexées en GIN (partie C) |
| **Héritage** | `event_log` → `order_event`, `price_event` | voir ci-dessous |

**Pourquoi l'héritage pour le journal.** Tous les événements partagent `occurred_at`, `actor`, `note` ; chaque type a ses colonnes typées (ancien/nouveau statut ; ancien/nouveau prix). `SELECT tableoid::regclass, * FROM event_log` donne l'historique **unifié** de la plateforme, `ONLY event_log` isole le parent, et chaque fille reste précise. Les clés primaires sont redéclarées sur chaque fille car PostgreSQL ne les hérite pas. Nous n'avons **pas** utilisé l'héritage pour `customer`/`seller` (une « personne » commune) : les clés étrangères (`orders.customer_id`, `product.seller_id`) devraient viser une hiérarchie, et l'héritage PostgreSQL ne propage ni les PK ni les FK — le journal, lui, n'est la cible d'aucune clé étrangère.

## 3. Logique PL/pgSQL

| Objet | Rôle |
|---|---|
| `shipping_fee_for(wilaya, sous-total)` | frais de livraison : gratuits dès 10 000 DA, sinon tarif de la wilaya (300 DA à Constantine, 450 Nord, 600 Hauts-Plateaux, 900 Sud) |
| `coupon_discount(coupon, sous-total)` | remise en %, plafonnée par `max_discount` et par le sous-total |
| `product_avg_rating(produit)` | note moyenne |
| `seller_net_revenue(vendeur, du, au)` | chiffre d'affaires du vendeur sur une période, net de la commission de la plateforme |
| `recalc_order_amounts(commande)` | recalcule sous-total, remise et frais (le total suit, colonne générée) |
| **T1** `trg_order_items_amounts` | à chaque insertion/modification/suppression de ligne → `recalc_order_amounts` (ancienne et nouvelle commande si la ligne change de commande) |
| **T2** `trg_order_status_guard` (BEFORE) | machine à états `pending→paid/cancelled`, `paid→shipped/cancelled`, `shipped→delivered` ; exige un paiement pour `paid`, une expédition pour `shipped`, une date de livraison pour `delivered` |
| **T3** `trg_order_status_log` | écrit chaque transition dans `order_event` |
| **T4** `trg_order_cancelled` | remet le stock **et** rend l'utilisation du coupon |
| **T5** `trg_price_history` | trace chaque changement de prix dans `price_event` (hausse / baisse en %) |
| **T6** `trg_review_verified` (BEFORE) | refuse un avis si le client n'a pas de commande **livrée** contenant le produit |
| **T7** `trg_payment_amount` (BEFORE) | refuse un paiement différent du total |
| **Procédures** | `place_order` (opération critique), `pay_order`, `cancel_order`, `ship_order`, `confirm_delivery`, `register_customer`, `refresh_reports` |

Les triggers s'enchaînent : `cancel_order` → `UPDATE orders` → T2 (transition autorisée ?) → T3 (journal) et T4 → `UPDATE product` (stock) + `UPDATE coupon`. Le scénario de `08_seed.sql` passe exclusivement par les procédures (commande, paiement, expédition, livraison, avis vérifié, coupon, annulation) et exerce donc toute la chaîne.

## 4. Opération critique : `place_order` sans survente ni sur-utilisation de coupon

**Risque.** Une commande consomme **deux ressources partagées** : le stock de chaque produit et les utilisations restantes d'un coupon (`FLASH50` n'en a qu'une). Avec une implémentation naïve — lire, vérifier, puis écrire une valeur calculée à partir de la lecture — deux clients simultanés lisent tous deux « stock = 1 » et « 0 / 1 utilisation », passent les contrôles et écrivent chacun « stock = 0 » et « 1 / 1 ». Résultat : **deux commandes pour un seul exemplaire, deux remises de 50 % pour un coupon unique**, alors que les compteurs semblent justes. C'est l'anomalie **lost update** (mise à jour perdue) : l'écriture de la première transaction est écrasée par la seconde.

**Solution : verrouillage pessimiste explicite** (en `READ COMMITTED`, niveau par défaut) :

```sql
FOR r IN SELECT product_id, SUM(quantity) qty FROM unnest(p_lines)
         GROUP BY product_id ORDER BY product_id LOOP      -- ordre fixe
    SELECT stock_quantity, price, is_active INTO v_stock, v_price, v_active
    FROM product WHERE product_id = r.product_id
    FOR UPDATE;                                            -- verrou de ligne
    IF v_stock < r.qty THEN RAISE EXCEPTION 'Stock insuffisant ...'; END IF;
    UPDATE product SET stock_quantity = v_stock - r.qty WHERE product_id = r.product_id;
    ...
END LOOP;
SELECT * INTO v_coupon FROM coupon WHERE code = upper(p_coupon_code) FOR UPDATE;  -- puis le coupon
IF v_coupon.used_count >= v_coupon.max_uses THEN RAISE EXCEPTION 'Coupon ... épuisé'; END IF;
```

`SELECT … FOR UPDATE` pose un verrou de ligne tenu jusqu'au `COMMIT`. La seconde session **attend** ; quand la première valide, PostgreSQL lui renvoie la **version validée la plus récente** de la ligne : elle voit `stock = 0` (ou `1 / 1`) et la procédure lève une exception, ce qui annule toute la commande (atomicité). Les contrôles et les écritures se font donc toujours sur une valeur à jour. Les `CHECK (stock_quantity >= 0)` et `CHECK (used_count <= max_uses)` restent un filet de sécurité.

**Interblocages.** Toutes les transactions verrouillent les produits par `product_id` croissant (doublons du panier fusionnés), **puis** le coupon : deux commandes concurrentes ne peuvent pas s'attendre mutuellement en cycle.

**Pourquoi ce choix.** Un `UPDATE … WHERE stock_quantity >= qty` atomique suffit pour un compteur isolé, mais ici il faut contrôler plusieurs lignes, lire le prix et l'état `is_active`, puis vérifier le coupon avec des messages d'erreur précis : le verrouillage explicite garde ces contrôles lisibles. `SERIALIZABLE` fonctionnerait aussi, mais imposerait à l'application de rejouer les transactions en échec (erreur 40001).

**Démonstration reproductible** (`demo/concurrency_demo.sh`, deux sessions simultanées, stock du produit 1 = 1, coupon `FLASH50` à 1 utilisation) :

| Scénario | Commandes créées | Stock final | Compteur FLASH50 | Verdict |
|---|---|---|---|---|
| 1. Naïf (lecture sans verrou + `pg_sleep(2)`) | **2** | 0 | 1 / 1 | survente **et** coupon utilisé 2 fois, compteurs faussement corrects |
| 2. `place_order` | **1** | 0 | 1 / 1 | B : « Stock insuffisant pour le produit 1 (reste 0, demandé 1) » |
| 3. `place_order`, stock = 50 (seul le coupon est disputé) | 1 avec coupon | 49 | 1 / 1 | B : « Coupon FLASH50 épuisé (1 / 1 utilisations) » |

`pay_order`, `cancel_order` et `ship_order` lisent aussi la commande `FOR UPDATE` : deux paiements simultanés sont sérialisés, et `UNIQUE (payment.order_id)` interdit en dernier recours le double paiement.

## 5. Vues

- `v_order_tracking` (`security_invoker = true`) : suivi d'une commande — montants détaillés, wilaya, paiement, transporteur, numéro de suivi, **date de livraison prévue** (date de commande + délai de la wilaya). La RLS du client s'applique à travers la vue.
- `v_seller_sales` (`security_invoker = true`) : ventes par produit ; un vendeur n'y voit que ses propres lignes.
- `v_product_card` : fiche catalogue publique (catégorie, boutique, wilaya du vendeur, nombre d'avis, note moyenne).
- **Vue matérialisée** `mv_revenue_by_wilaya_month` : par wilaya de livraison et par mois — nombre de commandes, chiffre d'affaires, panier moyen, frais de livraison encaissés, commandes avec coupon. Agrégation sur 1 M de commandes, tolérante à un léger retard : on la calcule une fois. Son index unique `(wilaya_code, month)` permet `REFRESH MATERIALIZED VIEW CONCURRENTLY` (lancé par `refresh_reports()`), qui ne bloque pas les lecteurs pendant le rafraîchissement.

## 6. Modèle de sécurité

Plutôt qu'une hiérarchie lecture / écriture / admin, les rôles suivent les **acteurs du domaine** :

| Rôle | Droits |
|---|---|
| `app_customer` | lecture du catalogue ; lecture de **ses** commandes, lignes, paiements, colis et de son profil (RLS) ; `UPDATE` de `phone` et `address` **seulement** (privilège par colonne) ; gestion de sa liste de souhaits et de ses avis ; commandes, paiement et annulation **uniquement** via `place_order`, `pay_order`, `cancel_order` |
| `app_seller` | lecture du catalogue ; création et modification de **ses** produits (RLS `USING`/`WITH CHECK`) sur des colonnes listées ; lecture des lignes de commande portant sur ses produits et des commandes qui les contiennent, limitée aux colonnes `order_id, order_date, status, ship_wilaya` (ni client, ni montant total) ; `seller_net_revenue` ; historique `price_event` |
| `app_admin` | tous les droits, politiques « tout voir » ; seul rôle autorisé à `ship_order`, `confirm_delivery`, `refresh_reports` |

Comptes de démonstration : `customer_user`, `seller_user`, `admin_user`. Les droits par défaut sont fermés (`REVOKE ALL … FROM PUBLIC` sur tables, séquences, routines et création dans le schéma).

**Row-Level Security sur 9 tables** : `customer`, `orders`, `order_items`, `payment`, `shipment`, `wishlist`, `review`, `product`, `price_event` (un vendeur ne voit que l'historique de prix de ses produits). `seller_net_revenue` est `SECURITY DEFINER` et refuse tout vendeur autre que l'appelant. L'identité vient de `app.customer_id` / `app.seller_id`, lus par `app_customer()` / `app_seller()` ; sans identité, aucune ligne privée n'est visible. Les politiques vendeur s'appuient l'une sur l'autre sans cycle : `orders_seller` lit `order_items`, filtrée par `items_seller`, qui lit seulement `product`.

**Écritures sensibles.** Aucun rôle applicatif n'écrit directement dans `orders`, `order_items`, `payment`, `shipment`, `coupon` ou le stock : tout passe par des procédures `SECURITY DEFINER` à `search_path` fixe, qui vérifient que l'appelant est bien le propriétaire. Les triggers qui écrivent dans ces tables sont aussi `SECURITY DEFINER`. Le journal enregistre `SESSION_USER` (le compte réellement connecté), pas le propriétaire des fonctions.

**Résultats de `demo/security_demo.sql`** (rejouable, terminé par `ROLLBACK`) : client sans identité → 0 commande ; client 1 → uniquement sa commande, aussi à travers la vue ; écriture directe dans `orders`, `payment`, `product` → *permission denied* ; commande au nom du client 2 → refus de la procédure ; avis sans achat livré → refus du trigger ; changement de téléphone accepté, d'e-mail refusé ; `ship_order` → *permission denied* ; vendeur 3 → seulement ses ventes et les colonnes autorisées de ses commandes, `SELECT customer_id FROM orders` refusé ; baisse de prix de son produit acceptée et tracée ; produit d'un autre vendeur → 0 ligne modifiée ; création au nom d'un autre vendeur → violation de la politique RLS ; admin → tout.

**Limites.** Le propriétaire des tables (`student`, superutilisateur du lab) contourne la RLS : les démos utilisent `SET ROLE`. Les paramètres `app.customer_id` / `app.seller_id` sont fixés par la couche applicative après authentification ; un utilisateur disposant d'un accès SQL direct pourrait les changer. La RLS protège ici des erreurs et des accès applicatifs, pas d'un client SQL malveillant (voir § 10).

## 7. Composant B — MongoDB

### 7.1 Modèle natif

Base `souqdz`, collection `catalog`, **un document par fiche produit** (25 000 documents) :

```json
{ "_id": 124, "sku": "SDZ-000124", "name": "Robe Eco 124", "price": 10319.56,
  "category": { "id": 4, "name": "Mode femme" },
  "seller": { "id": 45, "shop": "Souk Tassili 45", "wilaya": { "code": 19, "name": "Sétif" } },
  "tags": ["garantie", "made-in-dz"],
  "attributes": { "material": "coton", "color": "vert", "made_in": "Turquie" },
  "variants": [ { "sku": "SDZ-000124-S-0", "size": "S", "color": "vert", "extra_price": 0 },
                { "sku": "SDZ-000124-M-0", "size": "M", "color": "vert", "extra_price": 0 },
                { "sku": "SDZ-000124-L-0", "size": "L", "color": "vert", "extra_price": 0 } ],
  "package": { "length_cm": 34, "width_cm": 14, "height_cm": 9, "weight_kg": 2.6 },
  "rating": { "count": 4, "avg": 3.25, "histogram": { "1": 1, "2": 0, "3": 1, "4": 1, "5": 1 } },
  "recent_reviews": [ { "customer_id": 3896, "rating": 3, "comment": "Correct", "date": "2026-03-10" }, "…2 autres" ] }
```

Ce n'est pas une copie des tables :
- **`variants[]` change de forme selon la famille** : capacité × couleur (téléphonie, informatique), taille × couleur (mode — tailles S…XL, pointures 38…44 pour les chaussures), contenance (épicerie), aucune déclinaison ailleurs ;
- **computed pattern** : `rating` contient un résumé pré-calculé (nombre, moyenne, histogramme 1–5) — afficher les étoiles ne demande aucune agrégation ;
- **subset pattern** : `recent_reviews` ne garde que les **3 avis les plus récents** (un produit en a jusqu'à 5) ; l'historique complet reste dans PostgreSQL. Le document reste petit même pour un produit très commenté ;
- catégorie et vendeur (avec sa wilaya) sont **intégrés** : zéro jointure à l'affichage.

Une validation `$jsonSchema` impose les champs communs (et `maxItems: 3` sur `recent_reviews`) ; `attributes` et la forme des variantes restent libres. Index : `category.id + price`, `tags` (multikey), `attributes.brand + attributes.warranty_months`, `variants.color + variants.size` (multikey sur sous-documents), `seller.wilaya.code`, `rating.avg`, texte sur `name`.

### 7.2 Requêtes (`mongodb/02_queries.js`)

| # | Requête | Opérateurs |
|---|---|---|
| Q1 | articles disponibles en **noir taille M** à moins de 5 000 DA, avec la variante correspondante seulement | `$elemMatch`, projection positionnelle `variants.$` |
| Q2 | produits Lenovo avec garantie ≥ 18 mois, mieux notés d'abord | requête sur sous-document, tri |
| Q3 | **page de résultats « Téléphonie » en un seul aller-retour** : tranches de prix, répartition par marque, top 3 | agrégation `$facet` + `$bucket` + `$sortByCount` |
| Q4 | distribution des notes par catégorie, part des 5 étoiles | agrégation `$group` sur l'**histogramme pré-calculé** |
| Q5 | couleurs les plus déclinées dans la mode | agrégation `$unwind` sur `variants`, `$addToSet` |
| Q6 | offre par wilaya des vendeurs (produits, vendeurs, prix et note moyens) | agrégation `$group` sur sous-document |
| Q7 | recherche plein texte « huile premium » triée par pertinence + `explain("executionStats")` de Q1 | `$text`, `$meta` |
| Q8 | badge `coup-de-coeur` (note ≥ 4,5 et ≥ 3 avis) — **idempotente**, ne touche ni prix ni stock | `updateMany` |

8 requêtes dont **5 agrégations** (minimum demandé : 5 requêtes dont 1 agrégation).

### 7.3 Justification

**Schéma d'accès.** Pages de liste et fiches produit : une lecture doit renvoyer d'un coup le produit, sa catégorie, sa boutique, ses déclinaisons, ses étoiles et quelques avis ; la page de recherche affiche des **facettes** (prix, marque) ; on filtre sur des attributs qui n'existent que dans certaines familles (taille, capacité, contenance). Lecture très dominante, écriture rare.

**Pourquoi MongoDB.** Le document correspond exactement à l'écran : **une lecture, zéro jointure**. Les déclinaisons de formes différentes se stockent telles quelles, sans colonnes vides ni migration pour une nouvelle famille. `$elemMatch` interroge une déclinaison précise (noir **et** M dans le **même** élément), et `$facet` calcule toutes les facettes d'une page en un seul passage.

**Ce que PostgreSQL perdrait.** Les déclinaisons demanderaient une table `variant` à colonnes majoritairement nulles, ou un modèle attribut-valeur (EAV) coûteux en jointures, ou du JSONB — possible, mais le catalogue partagerait alors le moteur, le cache et les verrous des transactions de commande : un pic de navigation (soldes, Ramadan) pèserait directement sur les commandes. Le résumé d'avis devrait être recalculé ou maintenu par trigger. Séparer le catalogue permet de le répliquer et de le dimensionner indépendamment. **Ce que MongoDB perd** : intégrité référentielle et transactions multi-documents simples — c'est pourquoi prix, stock, coupons et commandes restent dans PostgreSQL.

*Vérification :* les deux scripts ont été exécutés sur le conteneur `mongo:8` du lab (MongoDB 8.3.13) (sortie dans `mongodb/results.txt`).

## 8. Composant C — performance

**Volume** (`performance/01_generate_data.sql`, `generate_series`, ~1 min) : **1 000 004 commandes**, 2 500 006 lignes, 829 905 paiements, 700 351 expéditions, sur 8 000 clients, 25 000 produits et 58 wilayas. La répartition est réaliste : Alger, Oran, Constantine et Sétif reçoivent davantage de commandes ; 62 % des commandes sont livrées ; `metadata` porte le canal (55 % application mobile), l'appareil et la campagne (`flash_aid` est volontairement rare : 0,2 %).

**Mesures** (`EXPLAIN (ANALYZE, BUFFERS)`, `performance/02_benchmark.sql`, sortie dans `performance/results.txt`) :

| # | Requête | Index | Avant | Après | Gain |
|---|---|---|---|---|---|
| Q1 | commandes à livrer à Constantine en juin 2026, triées par date (`ship_wilaya = 25 AND order_date` dans un mois) | B-tree composite `(ship_wilaya, order_date)` | Parallel Seq Scan + tri — **69,7 ms** | Bitmap Index Scan — **33,1 ms** | ×2,1 |
| Q2 | commandes de la campagne `flash_aid` passées depuis l'application (`metadata @> '{"campaign":"flash_aid","channel":"mobile_app"}'`) | **GIN** `jsonb_path_ops` sur `orders.metadata` | Parallel Seq Scan — **139,8 ms** | Bitmap Index Scan — **15,9 ms** | ×8,8 |
| Q3 | historique des ventes du produit 4242 (`order_items` ⋈ `orders`) | B-tree `order_items(product_id)` | Parallel Seq Scan sur 2,5 M lignes — **72,8 ms** | Bitmap Index Scan + Index Scan PK — **1,4 ms** | ×53 |

*Lecture des résultats.* Q1 renvoie ~2 500 lignes **dispersées** dans la table (les dates sont aléatoires) : même avec l'index, il faut encore lire de nombreuses pages, d'où un gain « seulement » ×2,1 — un `CLUSTER` ou un partitionnement par mois rapprocherait ces lignes. Q2 montre l'intérêt du GIN : la condition `@>` porte sur deux clés d'un document JSONB, qu'aucun B-tree ne sert. Q3 : la clé primaire `(order_id, product_id)` crée un index qui commence par `order_id`, inutilisable pour une recherche par produit seul — l'index dédié est nécessaire.

**Compromis : coût d'écriture et stockage.** Chaque `INSERT` dans `orders` doit maintenant mettre à jour **deux** index de plus, dont un GIN (un document JSONB produit plusieurs entrées). Insertion de 50 000 commandes, annulée par `ROLLBACK`, mesurée 3 fois : **sans** index d'étude 969,6 / 972,5 / 1 022,0 ms (médiane **972,5 ms**) ; **avec** 1 309,4 / 1 185,7 / 1 188,3 ms (médiane **1 188,3 ms**), soit **+22 %**. Stockage : `idx_orders_wilaya_date` 32 MB, `idx_orders_metadata_gin` 7,9 MB (compact grâce à `jsonb_path_ops`, qui ne sert en revanche que `@>`), `idx_items_product` 16 MB, pour des tables de 306 MB (`orders`) et 124 MB (`order_items`). Pour une table d'événements lue bien plus souvent qu'écrite par lots, ces gains (×2 à ×53) justifient le coût ; pour un flux d'écriture intense sans lecture ciblée (journal), on s'en abstiendrait.

*Environnement : mesures réalisées sur le conteneur `postgres:18` du lab. Les durées absolues varient d'une machine à l'autre.*

## 9. Reproductibilité

```bash
docker compose --profile sql --profile doc down -v
docker compose --profile sql --profile doc up -d
docker exec -i advdb-mongo mongosh -u student -p student --authenticationDatabase admin < mongodb/01_catalog.js
docker exec -i advdb-mongo mongosh -u student -p student --authenticationDatabase admin < mongodb/02_queries.js
docker exec -i advdb-postgres psql -U student -d advdb < performance/01_generate_data.sql
docker exec -i advdb-postgres psql -U student -d advdb < performance/02_benchmark.sql
bash demo/concurrency_demo.sh
docker exec -i advdb-postgres psql -U student -d advdb < demo/security_demo.sql
```

Les 8 fichiers de `postgres/initdb/` s'exécutent automatiquement à la création du volume (types → schéma → fonctions → triggers → procédures → vues → sécurité → données). La construction sur des volumes neufs, les deux démos et le benchmark ont été exécutés sur les conteneurs `postgres:18` et `mongo:8` du lab.

## 10. Réflexion : ce que nous changerions

- **Identité RLS** : remplacer les paramètres de session par une authentification dans une couche de confiance (ou un rôle PostgreSQL par vendeur).
- **Synchronisation PostgreSQL → MongoDB** : un *outbox* alimenté par les triggers (`price_event` en est déjà l'embryon) lu par un consommateur qui met à jour le catalogue, avec une cohérence à terme assumée.
- **Partitionnement** de `orders` par mois : Q1 lirait une seule partition, et les index plus petits réduiraient le coût d'écriture mesuré.
- **Panier persistant** : aujourd'hui le panier est transmis en `cart_line[]` au moment de la commande ; un panier conservé entre sessions irait naturellement dans un document MongoDB par client.
- **Neo4j** pour « les clients qui ont acheté X ont aussi acheté Y » (traversée de relations).
- **Bonus Citus** : non réalisé ; `orders` distribuée par `customer_id` serait le candidat naturel.

## Annexe — état par rapport à la grille de l'énoncé

| Exigence | État |
|---|---|
| ≥ 6 tables 3NF, PK, FK, CHECK / UNIQUE | Fait — 15 tables, écarts justifiés (§ 2.1) |
| Composite, tableau / collection, héritage | Fait — 3 composites, `TEXT[]`, `cart_line[]`, JSONB, héritage du journal (§ 2.2) |
| ≥ 2 fonctions, ≥ 1 trigger, ≥ 1 procédure | Fait — 5 fonctions métier, 7 triggers, 7 procédures (§ 3) |
| Opération critique + anomalie nommée | Fait — lost update sur stock et coupon, verrouillage `FOR UPDATE`, démo en 3 scénarios (§ 4) |
| ≥ 1 vue + 1 vue matérialisée | Fait — 3 vues + 1 vue matérialisée rafraîchie en `CONCURRENTLY` (§ 5) |
| Rôles + GRANT/REVOKE + RLS | Fait — 3 rôles métier, privilèges par colonne, RLS sur 9 tables (§ 6) |
| NoSQL : moteur adapté, modèle natif, ≥ 5 requêtes, justification | Fait — 8 requêtes dont 5 agrégations (§ 7) ; sorties dans `mongodb/results.txt` |
| Volume, 3 requêtes avant/après, GIN, compromis | Fait (§ 8) |
| Bonus Citus | Non réalisé |
| README et reconstruction propre | Fait (§ 9) |
