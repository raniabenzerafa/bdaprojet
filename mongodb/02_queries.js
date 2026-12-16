// SouqDZ — 8 requêtes MongoDB sur `catalog` (dont 5 agrégations). Rejouable (Q8 idempotente).
//   docker exec -i advdb-mongo mongosh -u student -p student --authenticationDatabase admin < mongodb/02_queries.js
db = db.getSiblingDB("souqdz");
const show = (title, res) => {
  print("\n=== " + title);
  (res.toArray ? res.toArray() : res).forEach(d => print(JSON.stringify(d)));
};

// Q1 — $elemMatch sur un tableau de sous-documents : chemises / robes disponibles en rouge taille M
show("Q1 variantes noir + M ($elemMatch)",
  db.catalog.find(
    { variants: { $elemMatch: { color: "noir", size: "M" } }, price: { $lt: 5000 } },
    { name: 1, price: 1, "variants.$": 1 }
  ).sort({ price: 1 }).limit(5));

// Q2 — Attributs imbriqués : électronique Condor avec au moins 18 mois de garantie, la mieux notée
show("Q2 Lenovo, garantie >= 18 mois",
  db.catalog.find(
    { "attributes.brand": "Lenovo", "attributes.warranty_months": { $gte: 18 } },
    { name: 1, price: 1, "attributes.warranty_months": 1, "rating.avg": 1 }
  ).sort({ "rating.avg": -1, _id: 1 }).limit(5));

// Q3 — AGRÉGATION $facet : la page de résultats « Téléphonie » en UN aller-retour
//      (histogramme de prix + répartition par marque + top 3 des mieux notés)
show("Q3 page de recherche Téléphonie ($facet)",
  db.catalog.aggregate([
    { $match: { "category.id": 1 } },
    { $facet: {
        tranches_prix: [ { $bucket: { groupBy: "$price", boundaries: [0, 20000, 40000, 60000, 80000, 100001],
                                      default: "autre", output: { produits: { $sum: 1 } } } } ],
        marques:       [ { $sortByCount: "$attributes.brand" } ],
        top_notes:     [ { $match: { "rating.count": { $gte: 3 } } }, { $sort: { "rating.avg": -1, _id: 1 } },
                         { $limit: 3 }, { $project: { name: 1, "rating.avg": 1 } } ]
    } }
  ]));

// Q4 — AGRÉGATION sur l'histogramme pré-calculé : distribution des notes par catégorie
//      (sans relire un seul avis : c'est l'intérêt du « computed pattern »)
show("Q4 distribution des notes par catégorie",
  db.catalog.aggregate([
    { $group: { _id: "$category.name",
                n1: { $sum: "$rating.histogram.1" }, n2: { $sum: "$rating.histogram.2" },
                n3: { $sum: "$rating.histogram.3" }, n4: { $sum: "$rating.histogram.4" },
                n5: { $sum: "$rating.histogram.5" }, avis: { $sum: "$rating.count" } } },
    { $addFields: { part_5_etoiles: { $round: [{ $divide: ["$n5", "$avis"] }, 3] } } },
    { $sort: { part_5_etoiles: -1 } },
    { $limit: 5 }
  ]));

// Q5 — AGRÉGATION $unwind sur les variantes : couleurs les plus proposées dans la mode
show("Q5 couleurs les plus déclinées (mode, $unwind variants)",
  db.catalog.aggregate([
    { $match: { "category.id": { $in: [4, 5, 6] } } },
    { $unwind: "$variants" },
    { $group: { _id: "$variants.color", declinaisons: { $sum: 1 },
                produits: { $addToSet: "$_id" } } },
    { $project: { declinaisons: 1, produits: { $size: "$produits" } } },
    { $sort: { declinaisons: -1 } }
  ]));

// Q6 — AGRÉGATION par wilaya du vendeur : offre, prix moyen et note moyenne
show("Q6 offre par wilaya des vendeurs",
  db.catalog.aggregate([
    { $group: { _id: "$seller.wilaya.name", produits: { $sum: 1 },
                vendeurs: { $addToSet: "$seller.id" },
                prix_moyen: { $avg: "$price" }, note_moyenne: { $avg: "$rating.avg" } } },
    { $project: { produits: 1, vendeurs: { $size: "$vendeurs" },
                  prix_moyen: { $round: ["$prix_moyen", 2] }, note_moyenne: { $round: ["$note_moyenne", 2] } } },
    { $sort: { produits: -1 } }
  ]));

// Q7 — Recherche plein texte + plan d'exécution (index texte)
show("Q7 recherche texte « huile premium »",
  db.catalog.find({ $text: { $search: "huile premium" } },
                  { name: 1, price: 1, score: { $meta: "textScore" } })
    .sort({ score: { $meta: "textScore" } }).limit(5));
const plan = db.catalog.find(
  { variants: { $elemMatch: { color: "noir", size: "M" } }, price: { $lt: 5000 } }
).explain("executionStats");
print("Plan Q1-bis : " + JSON.stringify(plan.queryPlanner.winningPlan.inputStage
        ? plan.queryPlanner.winningPlan.inputStage.stage : plan.queryPlanner.winningPlan.stage)
      + " — documents examinés : " + plan.executionStats.totalDocsExamined
      + " / renvoyés : " + plan.executionStats.nReturned);

// Q8 — Mise à jour IDEMPOTENTE : badge « coup de cœur » (note >= 4.5 avec au moins 3 avis).
//      Champ d'affichage dérivé uniquement : prix et stock ne sont jamais modifiés ici.
const r = db.catalog.updateMany(
  { "rating.avg": { $gte: 4.5 }, "rating.count": { $gte: 3 } },
  { $set: { badge: "coup-de-coeur" } });
print("\n=== Q8 badge coup-de-coeur : " + r.matchedCount + " correspondants, " + r.modifiedCount + " modifiés");
