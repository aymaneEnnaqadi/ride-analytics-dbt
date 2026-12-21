# InDrive Ride Analytics : un projet dbt de bout en bout

[🇬🇧 English](README.md) | 🇫🇷 Français

![dbt](https://img.shields.io/badge/dbt-1.12-FF694B?logo=dbt&logoColor=white)
![PostgreSQL](https://img.shields.io/badge/PostgreSQL-16-4169E1?logo=postgresql&logoColor=white)
![Docker](https://img.shields.io/badge/Docker-Compose-2496ED?logo=docker&logoColor=white)
![Tests](https://img.shields.io/badge/tests%20dbt-27%20au%20vert-brightgreen)

Un entrepôt de données analytique pour une application de VTC, construit avec **dbt** sur **PostgreSQL**. Les données opérationnelles brutes (chauffeurs, véhicules, zones, courses) sont transformées en un **schéma en étoile** testé, avec une **dimension à évolution lente**, une **table de faits incrémentale** et un **mart de performance des chauffeurs** basé sur des fonctions de fenêtrage.

![Graphe de lignage](docs/images/01_lineage_graph.png)

*Graphe de lignage de `dbt docs` : sources brutes (vert) → staging → snapshot / intermédiaire → marts.*

---

## Ce que ce projet démontre

| Compétence | Où |
| --- | --- |
| **Modélisation dimensionnelle** (schéma en étoile, grain explicite) | `fact_rides`, `dim_zone`, `dim_vehicle` |
| **Historisation SCD Type 2** avec les snapshots dbt | `snap_drivers` (historique des notes des chauffeurs) |
| **Chargement incrémental** avec une stratégie merge | `fact_rides` (`unique_key`, `is_incremental()`) |
| **Qualité des données comme garde-fou** : 27 tests, dont des tests dont on a prouvé qu'ils détectent les erreurs | `_staging__sources.yml`, `_marts__schema.yml` |
| **SQL avancé** : fonctions de fenêtrage (cumuls, classements) | `fact_driver_daily_earnings` |
| **Logique réutilisable** : macro Jinja, variable de projet | macro `rating_bracket`, `var('start_date')` |
| **Documentation** : chaque modèle et chaque colonne clé documentés dans `dbt docs` | tous les fichiers `*.yml` |

## Architecture

```text
 Seeds CSV ──► RAW ──────► STAGING ─────────► INTERMÉDIAIRE ──────► MARTS
               (brut)      (renommer, typer)  (joindre, enrichir)   (prêt pour le métier)
                                ▲
               SNAPSHOT ────────┘  (historique des notes, SCD Type 2)
```

| Couche | Modèles | Matérialisation | Rôle |
| --- | --- | --- | --- |
| Sources | `raw.raw_drivers`, `raw_vehicles`, `raw_zones`, `raw_ride_events` | seed | Données brutes telles que livrées, avec tests de source et contrôle de fraîcheur |
| Staging | `stg_drivers`, `stg_vehicles`, `stg_zones`, `stg_ride_events` | view | Renommer et typer uniquement ; courses filtrées par `var('start_date')` |
| Snapshot | `snap_drivers` | snapshot | Conserve chaque version de la note d'un chauffeur |
| Intermédiaire | `int_rides_enriched` | ephemeral | Course + version courante du chauffeur + véhicule + tranche de note |
| Marts | `dim_zone`, `dim_vehicle` | table | Dimensions SCD Type 1 |
| Marts | `fact_rides` | incremental (merge) | Une ligne par course |
| Marts | `fact_driver_daily_earnings` | table | Une ligne par chauffeur et par jour, cumul et classement du jour |

### Schéma en étoile

```mermaid
erDiagram
    fact_rides }o--|| snap_drivers : "driver_id"
    fact_rides }o--|| dim_vehicle : "vehicle_id"
    fact_rides }o--|| dim_zone : "pickup_zone_id"
    fact_rides }o--|| dim_zone : "dropoff_zone_id"
    fact_driver_daily_earnings }o--|| snap_drivers : "driver_id"

    fact_rides {
        varchar ride_id PK
        int driver_id FK
        int vehicle_id FK
        int pickup_zone_id FK
        int dropoff_zone_id FK
        numeric distance_km
        numeric fare_amount
        timestamp requested_at
        numeric driver_rating
        text rating_bracket
    }
    snap_drivers {
        varchar dbt_scd_id PK
        int driver_id
        varchar driver_name
        numeric rating
        timestamp dbt_valid_from
        timestamp dbt_valid_to
    }
    dim_vehicle {
        int vehicle_id PK
        int driver_id
        varchar vehicle_make
        varchar vehicle_type
    }
    dim_zone {
        int zone_id PK
        varchar zone_name
        varchar zone_city
    }
    fact_driver_daily_earnings {
        int driver_id
        date ride_date
        int rides
        numeric daily_earnings
        numeric running_earnings
        int daily_rank
    }
```

## Choix techniques clés

**1. Le grain d'abord.** `fact_rides` contient une ligne par demande de course (`ride_id`). Chaque jointure et chaque test protègent ce grain ; par exemple, la jointure au snapshot filtre sur `dbt_valid_to is null` pour qu'un chauffeur ayant deux versions de note ne duplique pas ses courses.

**2. De l'historique seulement là où il sert.** La note d'un chauffeur évolue et compte au moment de la course : les chauffeurs sont donc historisés avec un snapshot dbt (SCD Type 2, `strategy: check` sur `rating`). Les zones et les véhicules ne reçoivent que des corrections : ce sont de simples tables SCD Type 1. Aucun historique n'est stocké là où personne n'en a besoin.

**3. Une table de faits incrémentale avec merge.** `fact_rides` ne traite que les courses avec `requested_at >= max(requested_at)` et fusionne sur `ride_id`. Utiliser `>=` plutôt que `>` retraite sans risque le dernier horodatage, et le merge évite les doublons. Limites connues, vérifiées en pratique : les anciennes lignes gardent la note du moment de leur chargement, et un merge ne supprime jamais ; ces deux cas nécessitent `--full-refresh`.

**4. Le LEFT JOIN comme choix de test.** Le modèle intermédiaire utilise volontairement des LEFT JOIN. Un INNER JOIN supprimerait sans bruit une course dont le chauffeur est inconnu, et le test de relation passerait sur des données fausses. Avec un LEFT JOIN, la course est conservée et le test la détecte (voir plus bas).

**5. La logique dans une macro, les valeurs dans des variables.** La tranche de note est une logique réutilisable : c'est donc une macro (`rating_bracket`), qui traite d'abord les NULL pour qu'un chauffeur inconnu ne soit pas classé parmi les meilleurs. La date de début d'analyse est une valeur unique : c'est donc une variable (`start_date`).

➡️ Raisonnement complet pour chaque choix : [docs/design_decisions.fr.md](docs/design_decisions.fr.md)

## Qualité des données

27 tests s'exécutent à chaque build : `unique` / `not_null` sur chaque clé primaire, `accepted_values` sur les types de véhicules, `relationships` de la table de faits vers les chauffeurs et les zones, ainsi que des tests au niveau des sources.

**Preuve que les tests détectent de vrais problèmes.** Une course référençant un chauffeur inexistant (`driver_id = 999`) a été injectée dans les données brutes (24 tests à ce moment-là) :

```text
$ dbt test
6 of 24 FAIL 1 relationships_fact_rides_driver_id__driver_id__ref_snap_drivers_  [FAIL 1 in 0.16s]
15 of 24 FAIL 1 source_relationships_raw_raw_ride_events_driver_id__driver_id__source_raw_raw_drivers_  [FAIL 1 in 0.12s]
Done. PASS=22 WARN=0 ERROR=2 SKIP=0 NO-OP=0 REUSED=0 TOTAL=24
```

La ligne erronée a été détectée deux fois : dans la source brute et dans le mart. Tous les autres tests sont restés au vert : l'échec pointe vers un seul problème précis.

## Résultats

**dbt docs : chaque modèle est documenté**, avec son grain, sa matérialisation et ses tests :

![fact_rides dans dbt docs](docs/images/02_fact_rides_docs.png)

**Le SCD Type 2 en action.** Après deux changements de note, chaque chauffeur conserve tout son historique ; `dbt_valid_to = NULL` marque la version courante :

![Historique des notes des chauffeurs](docs/images/03_scd2_snapshot.png)

**Fonctions de fenêtrage.** Les gains d'un chauffeur : `running_earnings` cumule dans le temps (`PARTITION BY driver_id`), tandis que `daily_rank` compare tous les chauffeurs le même jour (`PARTITION BY ride_date`) :

![Gains quotidiens d'un chauffeur](docs/images/04_daily_earnings.png)

**L'organisation de l'entrepôt.** Les données brutes, le snapshot et les modèles dbt sont dans des schémas séparés ; les modèles de staging sont des vues, les marts sont des tables :

![Schémas de l'entrepôt](docs/images/05_schemas.png)

**Résultat du build :**

```text
$ dbt run && dbt test
Done. PASS=8 WARN=0 ERROR=0 SKIP=0 NO-OP=0 REUSED=0 TOTAL=8
Done. PASS=27 WARN=0 ERROR=0 SKIP=0 NO-OP=0 REUSED=0 TOTAL=27
```

## Démarrage rapide

Prérequis : Docker, Python 3.10+.

```bash
# 1. Démarrer PostgreSQL (port 5432) et Adminer (http://localhost:8082)
docker compose up -d

# 2. Installer dbt et configurer la connexion
python -m venv .venv && source .venv/bin/activate
pip install dbt-postgres
mkdir -p ~/.dbt && cp dbt_project/profiles.yml.example ~/.dbt/profiles.yml

# 3. Tout construire
cd dbt_project
dbt debug          # vérifier la connexion
dbt seed           # charger les CSV bruts
dbt snapshot       # premier snapshot des chauffeurs (avant dbt run)
dbt run            # construire tous les modèles
dbt test           # lancer les 27 tests

# 4. Parcourir la documentation et le graphe de lignage
dbt docs generate && dbt docs serve
```

**Testez vous-même le SCD Type 2.** Modifiez une note, puis relancez le snapshot :

```sql
UPDATE raw.raw_drivers SET rating = 4.2 WHERE driver_id = 3;
```

```bash
dbt snapshot && dbt run --select fact_rides --full-refresh
```

## Structure du projet

```text
.
├── docker-compose.yml               # PostgreSQL 16 + Adminer
├── docs/
│   ├── design_decisions.md          # raisonnement complet (EN)
│   ├── design_decisions.fr.md       # raisonnement complet (FR)
│   └── images/                      # captures utilisées dans ce README
└── dbt_project/
    ├── dbt_project.yml              # matérialisation par couche, variable start_date
    ├── seeds/                       # CSV bruts (chauffeurs, véhicules, zones, courses)
    ├── snapshots/
    │   └── snap_drivers.yml         # SCD Type 2 sur la note des chauffeurs
    ├── macros/
    │   ├── rating_bracket.sql       # note -> libellé de tranche
    │   └── generate_schema_name.sql # noms de schémas personnalisés (raw, snapshots)
    └── models/
        ├── staging/                 # 4 vues + sources (tests, fraîcheur)
        ├── intermediate/            # int_rides_enriched (ephemeral)
        └── marts/                   # dimensions, fact_rides, fact_driver_daily_earnings
```

## Prochaines améliorations

- **CI avec GitHub Actions** : lancer `dbt build` sur une base Postgres temporaire à chaque pull request.
- **Jointure point-in-time au snapshot** : relier chaque course à la version du chauffeur valide à `requested_at` plutôt qu'à la version courante, pour préserver l'historique sans `--full-refresh`.
- **Tests `dbt_utils`** : `unique_combination_of_columns` sur `(driver_id, ride_date)` pour le mart quotidien.
- **Fraîcheur des sources en CI** : faire échouer le pipeline quand les courses n'arrivent plus.

## À propos

Réalisé par **Aymane Ennaqadi** dans le cadre du Data Maroc Bootcamp (Module 6 : dbt & SQL avancé).

[![LinkedIn](https://img.shields.io/badge/LinkedIn-ennaqadi--aymane-0A66C2?logo=linkedin&logoColor=white)](https://www.linkedin.com/in/ennaqadi-aymane)
[![GitHub](https://img.shields.io/badge/GitHub-aymaneEnnaqadi-181717?logo=github&logoColor=white)](https://github.com/aymaneEnnaqadi)

> **Avertissement :** projet pédagogique utilisant des données synthétiques. Sans lien avec inDrive, ni approuvé ou soutenu par inDrive.
