# SouqDZ — Polyglot Persistence (PostgreSQL + MongoDB)

Projet final — Bases de données avancées (UEF11), Université Constantine 2, 2026/2027.
**SouqDZ** est une place de marché algérienne multi-vendeurs : livraison vers les 58 wilayas,
paiement CIB / Edahabia / à la livraison, coupons promotionnels à utilisations limitées,
expédition par transporteur et avis « achat vérifié ».

- **PostgreSQL** : cœur objet-relationnel et transactionnel (commandes, stock, coupons, paiements, sécurité).
- **MongoDB** : catalogue de navigation (`souqdz.catalog`), fiches produit avec déclinaisons et résumé d'avis.
- Lab Docker du cours, versions des moteurs inchangées.

## Structure

```text
├── docker-compose.yml
├── postgres/initdb/            # exécutés automatiquement, dans l'ordre, sur un volume neuf
│   ├── 01_types.sql            # composites address_type, dimensions_type, cart_line
│   ├── 02_schema.sql           # 15 tables (12 métier + journal hérité event_log -> order_event, price_event)
│   ├── 03_functions.sql        # app_customer/app_seller + 5 fonctions métier
│   ├── 04_triggers.sql         # 7 triggers (montants, machine à états, journal, annulation, prix, avis vérifié, paiement)
│   ├── 05_procedures.sql       # place_order (opération critique), pay/cancel/ship/confirm, register_customer
│   ├── 06_views.sql            # 3 vues + 1 vue matérialisée + refresh_reports()
│   ├── 07_security.sql         # rôles client / vendeur / admin, GRANT/REVOKE, colonnes, RLS sur 9 tables
│   └── 08_seed.sql             # 58 wilayas, 15 catégories, 80 vendeurs, 8 000 clients, 25 000 produits, 62 500 avis, 30 coupons
├── mongodb/
│   ├── 01_catalog.js           # 25 000 documents dérivés des mêmes formules que 08_seed.sql
│   └── 02_queries.js           # 8 requêtes dont 5 agrégations ($facet, $bucket, $unwind, $group…)
├── performance/
│   ├── 01_generate_data.sql    # 1 000 000 commandes, 2,5 M lignes, paiements, expéditions
│   ├── 02_benchmark.sql        # 3 requêtes : EXPLAIN (ANALYZE, BUFFERS) avant / après index
│   └── results.txt             # sortie de référence
├── demo/
│   ├── concurrency_demo.sh     # survente + coupon : version naïve vs place_order (FOR UPDATE)
│   ├── concurrency_unsafe.sql
│   └── security_demo.sql       # client, vendeur, admin : RLS, colonnes, procédures
└── report/report.md            # rapport écrit (français)
```

## Lancer

Les services utilisent des *profiles* Compose : un simple `docker compose up -d` ne démarre rien.

```bash
# Reconstruction propre (à faire avant la démo)
docker compose --profile sql --profile doc down -v
docker compose --profile sql --profile doc up -d
docker compose ps          # attendre l'état healthy de advdb-postgres

# MongoDB
docker exec -i advdb-mongo mongosh -u student -p student --authenticationDatabase admin < mongodb/01_catalog.js
docker exec -i advdb-mongo mongosh -u student -p student --authenticationDatabase admin < mongodb/02_queries.js

# Performance (≈ 1 min de chargement)
docker exec -i advdb-postgres psql -U student -d advdb < performance/01_generate_data.sql
docker exec -i advdb-postgres psql -U student -d advdb < performance/02_benchmark.sql > performance/results.txt

# Démos
bash demo/concurrency_demo.sh
docker exec -i advdb-postgres psql -U student -d advdb < demo/security_demo.sql
```

Requêtes utiles pendant la démo :

```sql
SET app.customer_id = '1';
CALL place_order(1, ARRAY[ROW(10,1)::cart_line, ROW(20,2)::cart_line], 25::SMALLINT, 'RAMADAN20', NULL);
CALL pay_order(<id>, 'edahabia');
CALL ship_order(<id>, 'Yalidine');  CALL confirm_delivery(<id>);
SELECT * FROM v_order_tracking;
SELECT tableoid::regclass, * FROM event_log ORDER BY event_id DESC LIMIT 10;   -- héritage
```

## Points de conception

- **Opération critique** : `place_order` verrouille les produits (`SELECT … FOR UPDATE`, par `product_id` croissant) puis le coupon ; empêche le *lost update* (survente, coupon utilisé au-delà de sa limite). Démontré par `demo/concurrency_demo.sh`.
- **Total de commande** = colonne générée (`subtotal + shipping_fee − discount`) ; ses composants sont recalculés par trigger.
- **Sécurité** : trois rôles métier (`app_customer`, `app_seller`, `app_admin`) ; identité par `SET app.customer_id` / `SET app.seller_id` ; toutes les écritures sensibles passent par des procédures `SECURITY DEFINER` à `search_path` fixe.
- **MongoDB** est un modèle de lecture : PostgreSQL reste la source de vérité pour le prix, le stock et les commandes.
- Comptes de démo (lab uniquement) : `customer_user/customer`, `seller_user/seller`, `admin_user/admin`.
