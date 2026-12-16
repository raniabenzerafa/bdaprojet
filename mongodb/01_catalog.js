// SouqDZ — MongoDB : collection `catalog` (un document = une fiche produit complète)
//   docker exec -i advdb-mongo mongosh -u student -p student --authenticationDatabase admin < mongodb/01_catalog.js
//
// Le catalogue est DÉRIVÉ du domaine PostgreSQL : mêmes _id (= product_id), sku, noms, prix,
// tags, attributs et avis, générés par les mêmes formules que postgres/initdb/08_seed.sql.
// Ce que le modèle document ajoute :
//   - variants[]      : déclinaisons (taille, couleur, capacité) dont la forme dépend de la famille
//   - rating          : résumé pré-calculé (nombre, moyenne, histogramme 1..5)  -> « computed pattern »
//   - recent_reviews  : les 3 avis les plus récents seulement                     -> « subset pattern »
//   - category / seller intégrés (lecture sans jointure)
// PostgreSQL reste la source de vérité pour le prix, le stock et les commandes.

db = db.getSiblingDB("souqdz");
db.catalog.drop();

const N_PRODUCTS = 25000, N_CUSTOMERS = 8000;
const CATS = ["Téléphonie","Informatique","Électroménager","Mode femme","Mode homme","Chaussures",
  "Beauté & parfums","Maison & cuisine","Sport & loisirs","Bébé & jouets","Livres & scolaire",
  "Auto & moto","Épicerie fine","Artisanat","Bricolage"];
const NOUNS = ["Smartphone","Laptop","Climatiseur","Robe","Chemise","Baskets","Parfum","Cocotte",
  "Raquette","Poussette","Manuel","Casque moto","Huile d'olive","Tapis berbère","Perceuse"];
const ADJ = ["Pro","Ultra","Classic","Smart","Eco","Max","Lite","Premium"];
const TAGS = ["nouveau","promo","populaire","made-in-dz","garantie","livraison-gratuite","best-seller","import","eco","premium"];
const BRANDS = ["Condor","Samsung","Iris","Xiaomi","Lenovo","Brandt"];
const COLORS = ["noir","blanc","bleu","rouge","vert","gris"];
const FABRICS = ["coton","lin","cuir","polyester"];
const ORIGINS = ["Algérie","Turquie","Chine"];
const MATERIALS = ["bois","inox","céramique","plastique"];
const RATINGS = [5,4,5,3,4,2,5,1,4,5];
const COMMENTS = ["Très déçu","Pas terrible","Correct","Bon produit","Excellent, je recommande"];
// vendeurs : mêmes formules que 08_seed.sql
const SHOP_A = ["Souk","Dar","Bazar","Maison","Atelier"];
const SHOP_B = ["El Bahia","Cirta","El Djazair","Hodna","Saoura","Tassili","Djurdjura","Aurès"];
const SELLER_WILAYA = [[16,"Alger"],[31,"Oran"],[25,"Constantine"],[9,"Blida"],
                       [23,"Annaba"],[19,"Sétif"],[5,"Batna"],[13,"Tlemcen"]];
const DAY = 86400000, D2025 = Date.UTC(2025, 0, 1);
const money = x => Math.round(x * 100) / 100;

function attributesFor(i, cat) {          // = colonne JSONB product.attributes
  if (cat <= 3)  return { brand: BRANDS[i % 6], warranty_months: 6 * (1 + i % 4), color: COLORS[i % 6] };
  if (cat <= 6)  return { material: FABRICS[i % 4], color: COLORS[i % 6], made_in: ORIGINS[i % 3] };
  if (cat <= 10) return { origin: ORIGINS[i % 3], material: MATERIALS[i % 4] };
  return { origin: ORIGINS[i % 3], handmade: i % 5 === 0 };
}

function variantsFor(i, cat, sku) {       // propre au document : forme variable selon la famille
  if (cat <= 2)                            // téléphonie / informatique : capacité x couleur
    return [64, 128, 256].slice(0, 1 + i % 3).map((gb, k) => ({
      sku: sku + "-" + gb, storage_gb: gb, color: COLORS[(i + k) % 6], extra_price: k * 4000 }));
  if (cat >= 4 && cat <= 6) {              // mode / chaussures : tailles x couleurs
    const sizes = cat === 6 ? [38, 40, 42, 44] : ["S", "M", "L", "XL"];
    const out = [];
    for (let c = 0; c < 1 + i % 2; c++)
      for (const s of sizes.slice(0, 2 + i % 3))
        out.push({ sku: sku + "-" + s + "-" + c, size: s, color: COLORS[(i + c) % 6], extra_price: 0 });
    return out;
  }
  if (cat === 13)                          // épicerie : contenance
    return [{ sku: sku + "-50", volume_cl: 50, extra_price: 0 },
            { sku: sku + "-100", volume_cl: 100, extra_price: 600 }];
  return [];                               // produit sans déclinaison
}

function buildProduct(i) {
  const cat = 1 + (i - 1) % 15, s = 1 + i % 80, sku = "SDZ-" + String(i).padStart(6, "0");
  const tags = [TAGS[i % 10], TAGS[(i * 3 + 1) % 10]];
  if (i % 125 === 0) tags.push("edition-limitee");

  const reviews = [];
  for (let k = 0; k < i % 6; k++) {
    const r = RATINGS[(i + 3 * k) % 10];
    reviews.push({ customer_id: ((i * 31 + k * 17) % N_CUSTOMERS) + 1, rating: r,
                   comment: COMMENTS[r - 1], date: new Date(D2025 + ((i * 13 + k * 7) % 600) * DAY) });
  }
  const hist = { "1": 0, "2": 0, "3": 0, "4": 0, "5": 0 };
  reviews.forEach(r => hist[r.rating]++);
  const sum = reviews.reduce((a, r) => a + r.rating, 0);
  reviews.sort((a, b) => b.date - a.date);

  return {
    _id: i, sku: sku,
    name: NOUNS[cat - 1] + " " + ADJ[i % 8] + " " + i,
    price: money((50000 + (i * 7919) % 9950000) / 100),
    category: { id: cat, name: CATS[cat - 1] },
    seller: { id: s, shop: SHOP_A[s % 5] + " " + SHOP_B[s % 8] + " " + s,
              wilaya: { code: SELLER_WILAYA[s % 8][0], name: SELLER_WILAYA[s % 8][1] } },
    tags: tags,
    attributes: attributesFor(i, cat),
    variants: variantsFor(i, cat, sku),
    package: { length_cm: 10 + i % 50, width_cm: 10 + i % 40, height_cm: 5 + i % 30,
               weight_kg: money(0.2 + (i % 50) / 10) },
    rating: { count: reviews.length,
              avg: reviews.length ? money(sum / reviews.length) : null,
              histogram: hist },
    recent_reviews: reviews.slice(0, 3),
    created_at: new Date(D2025 + (i % 500) * DAY)
  };
}

db.createCollection("catalog", {
  validator: { $jsonSchema: {
    bsonType: "object",
    required: ["_id", "sku", "name", "price", "category", "seller", "tags", "attributes", "variants", "rating"],
    properties: {
      price: { bsonType: ["double", "int"], minimum: 0 },
      tags: { bsonType: "array", items: { bsonType: "string" } },
      attributes: { bsonType: "object" },
      variants: { bsonType: "array", items: { bsonType: "object", required: ["sku"] } },
      recent_reviews: { bsonType: "array", maxItems: 3 },
      rating: { bsonType: "object", required: ["count", "histogram"] }
    } } }
});

let batch = [];
for (let i = 1; i <= N_PRODUCTS; i++) {
  batch.push(buildProduct(i));
  if (batch.length === 1000) { db.catalog.insertMany(batch); batch = []; }
}
if (batch.length) db.catalog.insertMany(batch);

db.catalog.createIndex({ "category.id": 1, price: 1 });
db.catalog.createIndex({ tags: 1 });                                   // multikey
db.catalog.createIndex({ "attributes.brand": 1, "attributes.warranty_months": 1 });
db.catalog.createIndex({ "variants.color": 1, "variants.size": 1 });   // multikey sur sous-documents
db.catalog.createIndex({ "seller.wilaya.code": 1 });
db.catalog.createIndex({ "rating.avg": -1 });
db.catalog.createIndex({ name: "text" });

print("catalog : " + db.catalog.countDocuments() + " documents");
