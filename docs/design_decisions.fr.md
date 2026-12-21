# Choix de conception (questions du cours)

[🇬🇧 English](design_decisions.md) | 🇫🇷 Français · [← Retour au README](../README.fr.md)

Réponses aux questions « justifier / choisir » de l'exercice (Data Maroc Bootcamp, Module 6 : dbt & SQL avancé).
Chaque réponse a été vérifiée en exécutant le scénario sur l'entrepôt de données.

## Q4 – Grain de `fact_rides`

Une ligne de `fact_rides` représente une demande de course, identifiée par `ride_id`, au moment où elle a été demandée (`requested_at`), reliée à son chauffeur, son véhicule, sa zone de départ et sa zone d'arrivée.

- **Clé primaire :** `ride_id` (unique dans la source : 407 lignes, 0 doublon)
- **Clés étrangères :** `driver_id`, `vehicle_id` (via le chauffeur), `pickup_zone_id`, `dropoff_zone_id`
- **Mesures :** `distance_km`, `fare_amount`
- **Colonne temporelle :** `requested_at`, utilisée aussi comme filtre incrémental

## Q5 – Pourquoi le SCD Type 1 suffit pour `dim_vehicle` et `dim_zone`

Le nom d'une zone ou la marque, le modèle et le type d'un véhicule ne changent presque jamais, et quand ils changent, c'est une correction : InDrive veut alors que toutes les courses passées affichent la valeur corrigée. Aucune question métier ne dépend de « comment s'appelait cette zone le jour de la course », donc écraser la valeur (Type 1) suffit.

## Q6 – Pourquoi un snapshot pour la note des chauffeurs, et pas pour les véhicules ou les zones

La note (`rating`) d'un chauffeur évolue dans le temps, et sa valeur au moment de la course compte pour l'analyse (par exemple « les chauffeurs notés sous 4,5 reçoivent-ils moins de courses ? »). Un modèle `table` est reconstruit à chaque `dbt run` et écraserait l'ancienne note pour toujours. Le snapshot conserve chaque version avec `dbt_valid_from` / `dbt_valid_to`. Les véhicules et les zones n'ont pas ce besoin (voir Q5) : un snapshot ajouterait du stockage et de la complexité sans valeur analytique.

Dans le snapshot, `driver_id` n'est pas unique (une ligne par version) : la clé primaire testée est donc `dbt_scd_id`.

## Q7 – Pourquoi un LEFT JOIN dans `int_rides_enriched`, et pourquoi c'est important pour les tests

`int_rides_enriched` relie chaque course à la version courante du chauffeur dans le snapshot (`dbt_valid_to is null`, placé dans la clause `ON`) et au véhicule du chauffeur, avec un LEFT JOIN.

Si une course référence un chauffeur inexistant, un INNER JOIN supprimerait la course sans rien dire : elle n'arriverait jamais dans `fact_rides`, et le test `relationships` sur `fact_rides.driver_id` passerait alors que les données sont fausses. Avec un LEFT JOIN, la course est conservée (avec une note NULL) et le test échoue, ce qui est exactement le rôle d'un contrôle qualité.

`driver_id` est pris côté course (`r.driver_id`, pas `d.driver_id`), car le test `relationships` ignore les NULL.

## Q9 – Macro ou variable pour la tranche de note ?

Une macro. Une variable contient une seule valeur (comme `start_date`), alors que la tranche de note est de la logique : une expression `CASE` qui prend une colonne en entrée et renvoie un libellé (`below 4.5` / `4.5-4.8` / `above 4.8`). Une macro permet d'écrire cette logique une seule fois et de la réutiliser sur n'importe quelle colonne.

La macro traite d'abord le `NULL` (`unknown`), pour qu'une course sans chauffeur connu ne soit pas classée à tort `above 4.8`.

## Q10 – Changer une note, puis exécuter `fact_rides` sans `--full-refresh`

**Test :** la note du chauffeur 3 est passée de 4,9 à 4,2 dans `raw.raw_drivers`, puis `dbt snapshot` et `dbt run --select fact_rides`.

**Résultat :** 19 des 20 courses du chauffeur 3 affichaient encore **4,9 (l'ancienne note)**. Une seule affichait 4,2, car c'était la dernière course de la table et le filtre `>=` l'a retraitée.

**Pourquoi :** `fact_rides` est incrémental : chaque exécution ne traite que les courses avec `requested_at >= max(requested_at)` déjà présent dans la table. Les anciennes courses ne sont jamais relues, leur note reste figée à la valeur qu'elle avait lors de leur insertion.

**Correction :** l'option unique `--full-refresh` (`dbt run --select fact_rides --full-refresh`) reconstruit toute la table, et les 20 courses affichent alors 4,2.

**Compromis :** comme le modèle intermédiaire se joint à la version *courante* du snapshot, après un full refresh chaque course affiche la note d'aujourd'hui, pas celle du moment de la course.

## Q12 – Insérer une course avec un chauffeur inexistant

**Test :** insertion de `ride_ghost_test` avec `driver_id = 999` dans `raw.raw_ride_events`, reconstruction de `fact_rides`, puis `dbt test`.

**Résultat :** sur les marts, **seul `relationships_fact_rides_driver_id__driver_id__ref_snap_drivers_` a échoué** (FAIL 1). `unique` / `not_null` sur `ride_id` et les relations vers les zones sont restés au vert. Le test de source `source_relationships_raw_raw_ride_events_driver_id` a aussi échoué, car un test de relation existe aussi sur la source brute : la ligne erronée est détectée à l'entrée et dans le mart.

Cela prouve que le LEFT JOIN est le bon choix : la course fantôme est arrivée dans `fact_rides` (avec `rating_bracket = 'unknown'`) et le test l'a détectée. Avec un INNER JOIN, la course aurait disparu et le test du mart serait passé.

**Nettoyage :** supprimer la ligne dans la table brute ne suffisait pas, car un merge incrémental insère et met à jour mais ne supprime jamais : `fact_rides` a de nouveau eu besoin de `--full-refresh`.

## Q14 – Le modèle éphémère apparaît-il dans le graphe de lignage ?

Oui. `int_rides_enriched` apparaît dans le graphe de lignage de `dbt docs`, entre `stg_ride_events` / `snap_drivers` / `stg_vehicles` et `fact_rides`, car le graphe est construit à partir des dépendances `ref()` du code (`manifest.json`), et non à partir de ce qui existe dans la base.

Il n'a en revanche aucune information de catalogue (ni types de colonnes, ni nombre de lignes), car `catalog.json` est lu dans Postgres et aucune table n'existe : dbt injecte le modèle sous forme de CTE dans `fact_rides`. C'est aussi pourquoi `dbt run` indique « Found 9 models » mais n'en construit que 8.

## Preuve d'exécution

```text
dbt run   ->  Done. PASS=8 WARN=0 ERROR=0 SKIP=0 NO-OP=0 REUSED=0 TOTAL=8
dbt test  ->  Done. PASS=27 WARN=0 ERROR=0 SKIP=0 NO-OP=0 REUSED=0 TOTAL=27
```
