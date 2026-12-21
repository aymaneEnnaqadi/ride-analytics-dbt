# InDrive Ride Analytics: an end-to-end dbt project

🇬🇧 English | [🇫🇷 Français](README.fr.md)

![dbt](https://img.shields.io/badge/dbt-1.12-FF694B?logo=dbt&logoColor=white)
![PostgreSQL](https://img.shields.io/badge/PostgreSQL-16-4169E1?logo=postgresql&logoColor=white)
![Docker](https://img.shields.io/badge/Docker-Compose-2496ED?logo=docker&logoColor=white)
![Tests](https://img.shields.io/badge/dbt%20tests-27%20passing-brightgreen)

A ride-hailing analytics warehouse built with **dbt** on **PostgreSQL**. Raw operational data (drivers, vehicles, zones, ride events) is turned into a tested **star schema** with a **slowly changing dimension**, an **incremental fact table** and a **driver performance mart** built with window functions.

![Lineage graph](docs/images/01_lineage_graph.png)

*Lineage graph from `dbt docs`: raw sources (green) → staging → snapshot / intermediate → marts.*

---

## What this project demonstrates

| Skill | Where |
| --- | --- |
| **Dimensional modeling** (star schema, explicit grain) | `fact_rides`, `dim_zone`, `dim_vehicle` |
| **SCD Type 2** history with dbt snapshots | `snap_drivers` (driver rating history) |
| **Incremental loading** with a merge strategy | `fact_rides` (`unique_key`, `is_incremental()`) |
| **Data quality as a gate**: 27 tests, including tests proven to catch bad data | `_staging__sources.yml`, `_marts__schema.yml` |
| **Advanced SQL**: window functions (running totals, rankings) | `fact_driver_daily_earnings` |
| **Reusable logic**: Jinja macro, project variable | `rating_bracket` macro, `var('start_date')` |
| **Documentation**: every model and key column documented in `dbt docs` | all `*.yml` files |

## Architecture

```text
 CSV seeds ──► RAW ──────► STAGING ──────► INTERMEDIATE ──────► MARTS
               (as is)     (rename, cast)  (join, enrich)       (business-ready)
                                ▲
               SNAPSHOT ────────┘  (driver rating history, SCD Type 2)
```

| Layer | Models | Materialization | Job |
| --- | --- | --- | --- |
| Sources | `raw.raw_drivers`, `raw_vehicles`, `raw_zones`, `raw_ride_events` | seed | Raw data as delivered, with source tests and a freshness check |
| Staging | `stg_drivers`, `stg_vehicles`, `stg_zones`, `stg_ride_events` | view | Rename and cast only; rides filtered by `var('start_date')` |
| Snapshot | `snap_drivers` | snapshot | Keeps every version of a driver's rating |
| Intermediate | `int_rides_enriched` | ephemeral | Ride + current driver version + vehicle + rating bracket |
| Marts | `dim_zone`, `dim_vehicle` | table | SCD Type 1 dimensions |
| Marts | `fact_rides` | incremental (merge) | One row per ride |
| Marts | `fact_driver_daily_earnings` | table | One row per driver per day, running total and daily rank |

### Star schema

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

## Key engineering decisions

**1. Grain first.** `fact_rides` has one row per ride request (`ride_id`). Every join and test was designed to protect this grain; for example, the snapshot join filters on `dbt_valid_to is null` so a driver with two rating versions does not duplicate their rides.

**2. History only where it matters.** Driver ratings change over time and matter at ride time, so drivers are historized with a dbt snapshot (SCD Type 2, `strategy: check` on `rating`). Zones and vehicles only receive corrections, so they are plain SCD Type 1 tables. No history is stored where nobody needs it.

**3. Incremental fact with merge.** `fact_rides` only processes rides with `requested_at >= max(requested_at)` and merges on `ride_id`. Using `>=` instead of `>` safely reprocesses the last timestamp, and the merge prevents duplicates. Known trade-offs, verified in practice: old rows keep the rating they were loaded with, and a merge never deletes, so both cases need `--full-refresh`.

**4. LEFT JOIN as a testing decision.** The intermediate model uses LEFT JOINs on purpose. An INNER JOIN would silently drop a ride with an unknown driver, and the relationship test would pass on broken data. With a LEFT JOIN the ride survives, and the test catches it (see below).

**5. Logic in a macro, values in variables.** The rating bracket is reusable logic, so it is a macro (`rating_bracket`), with NULL handled first so unknown drivers are not labelled as top drivers. The analysis start date is a single value, so it is a variable (`start_date`).

➡️ Full reasoning for each decision: [docs/design_decisions.md](docs/design_decisions.md)

## Data quality

27 tests run on every build: `unique` / `not_null` on every primary key, `accepted_values` on vehicle types, `relationships` from the fact table to drivers and zones, plus source-level tests.

**Proof that the tests catch real problems.** A ride referencing a driver that does not exist (`driver_id = 999`) was injected into the raw data (24 tests at the time):

```text
$ dbt test
6 of 24 FAIL 1 relationships_fact_rides_driver_id__driver_id__ref_snap_drivers_  [FAIL 1 in 0.16s]
15 of 24 FAIL 1 source_relationships_raw_raw_ride_events_driver_id__driver_id__source_raw_raw_drivers_  [FAIL 1 in 0.12s]
Done. PASS=22 WARN=0 ERROR=2 SKIP=0 NO-OP=0 REUSED=0 TOTAL=24
```

The bad row was caught twice: at the raw source and in the mart. Every other test still passed, so the failure points to exactly one problem.

## Results

**dbt docs: every model is documented**, with its grain, materialization and tests:

![fact_rides in dbt docs](docs/images/02_fact_rides_docs.png)

**SCD Type 2 in action.** After two rating changes, each driver keeps their full history; `dbt_valid_to = NULL` marks the current version:

![Driver rating history](docs/images/03_scd2_snapshot.png)

**Window functions.** One driver's earnings: `running_earnings` accumulates over time (`PARTITION BY driver_id`), while `daily_rank` compares all drivers on the same day (`PARTITION BY ride_date`):

![Driver daily earnings](docs/images/04_daily_earnings.png)

**The warehouse layout.** Raw data, the snapshot and the dbt models live in separate schemas; staging models are views, marts are tables:

![Warehouse schemas](docs/images/05_schemas.png)

**Build output:**

```text
$ dbt run && dbt test
Done. PASS=8 WARN=0 ERROR=0 SKIP=0 NO-OP=0 REUSED=0 TOTAL=8
Done. PASS=27 WARN=0 ERROR=0 SKIP=0 NO-OP=0 REUSED=0 TOTAL=27
```

## Quickstart

Requirements: Docker, Python 3.10+.

```bash
# 1. Start PostgreSQL (port 5432) and Adminer (http://localhost:8082)
docker compose up -d

# 2. Install dbt and configure the connection
python -m venv .venv && source .venv/bin/activate
pip install dbt-postgres
mkdir -p ~/.dbt && cp dbt_project/profiles.yml.example ~/.dbt/profiles.yml

# 3. Build everything
cd dbt_project
dbt debug          # connection check
dbt seed           # load the raw CSVs
dbt snapshot       # first snapshot of drivers (must run before dbt run)
dbt run            # build all models
dbt test           # run the 27 tests

# 4. Browse the documentation and lineage graph
dbt docs generate && dbt docs serve
```

**Try the SCD Type 2 behaviour yourself.** Change a rating, then snapshot again:

```sql
UPDATE raw.raw_drivers SET rating = 4.2 WHERE driver_id = 3;
```

```bash
dbt snapshot && dbt run --select fact_rides --full-refresh
```

## Project structure

```text
.
├── docker-compose.yml               # PostgreSQL 16 + Adminer
├── docs/
│   ├── design_decisions.md          # full reasoning (EN)
│   ├── design_decisions.fr.md       # full reasoning (FR)
│   └── images/                      # screenshots used in this README
└── dbt_project/
    ├── dbt_project.yml              # materializations per layer, start_date variable
    ├── seeds/                       # raw CSVs (drivers, vehicles, zones, ride events)
    ├── snapshots/
    │   └── snap_drivers.yml         # SCD Type 2 on driver rating
    ├── macros/
    │   ├── rating_bracket.sql       # rating -> bracket label
    │   └── generate_schema_name.sql # custom schema names (raw, snapshots)
    └── models/
        ├── staging/                 # 4 views + sources (tests, freshness)
        ├── intermediate/            # int_rides_enriched (ephemeral)
        └── marts/                   # dims, fact_rides, fact_driver_daily_earnings
```

## What I would add next

- **CI with GitHub Actions**: run `dbt build` against a throwaway Postgres on every pull request.
- **Point-in-time join to the snapshot**: join rides to the driver version valid at `requested_at` instead of the current one, so history is preserved without `--full-refresh`.
- **`dbt_utils` tests**: `unique_combination_of_columns` on `(driver_id, ride_date)` for the daily mart.
- **Source freshness in CI**: fail the pipeline when ride events stop arriving.

## About

Built by **Aymane Ennaqadi** as part of the Data Maroc Bootcamp (Module 6: dbt & SQL Advanced).

[![LinkedIn](https://img.shields.io/badge/LinkedIn-ennaqadi--aymane-0A66C2?logo=linkedin&logoColor=white)](https://www.linkedin.com/in/ennaqadi-aymane)
[![GitHub](https://img.shields.io/badge/GitHub-aymaneEnnaqadi-181717?logo=github&logoColor=white)](https://github.com/aymaneEnnaqadi)

> **Disclaimer:** educational project using synthetic data. Not affiliated with, endorsed by or connected to inDrive.
