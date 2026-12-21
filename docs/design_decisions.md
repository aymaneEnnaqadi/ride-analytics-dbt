# Design decisions (course questions)

🇬🇧 English | [🇫🇷 Français](design_decisions.fr.md) · [← Back to README](../README.md)

Answers to the justify/choose questions of the exercise (Data Maroc Bootcamp, Module 6: dbt & SQL Advanced).
Every answer was checked by running the scenario against the warehouse.

## Q4 – Grain of `fact_rides`

One row in `fact_rides` represents one ride request, identified by `ride_id`, at the moment it was requested (`requested_at`), linked to its driver, vehicle, pickup zone and dropoff zone.

- **Primary key:** `ride_id` (unique in the source: 407 rows, 0 duplicates)
- **Foreign keys:** `driver_id`, `vehicle_id` (via the driver), `pickup_zone_id`, `dropoff_zone_id`
- **Measures:** `distance_km`, `fare_amount`
- **Time column:** `requested_at`, also used as the incremental filter

## Q5 – Why SCD Type 1 is enough for `dim_vehicle` and `dim_zone`

A zone's name or a vehicle's make, model and type almost never change, and when they do it is a correction, so InDrive wants every past ride to show the corrected value rather than the old one. No business question depends on "what was this zone called on the day of the ride", so overwriting (Type 1) is enough.

## Q6 – Why a snapshot for driver ratings, and not for vehicles or zones

A driver's `rating` changes over time, and the value at the time of the ride matters for analysis (for example "did drivers rated below 4.5 get fewer rides?"). A table model is rebuilt from scratch on every `dbt run` and would overwrite the old rating, losing it forever. The snapshot keeps every version with `dbt_valid_from` / `dbt_valid_to`. Vehicles and zones have no such need (see Q5), so a snapshot there would add storage and complexity for no analytical value.

In the snapshot `driver_id` is not unique (one row per version), so the primary key tested is `dbt_scd_id`.

## Q7 – Why LEFT JOIN in `int_rides_enriched`, and why it matters for the tests

`int_rides_enriched` joins each ride to the driver's current snapshot version (`dbt_valid_to is null`, placed in the `ON` clause) and to the driver's vehicle with a LEFT JOIN.

If a ride references a driver that does not exist, an INNER JOIN would silently drop the ride: it would never reach `fact_rides`, and the `relationships` test on `fact_rides.driver_id` would pass even though the data is broken. With a LEFT JOIN the ride is kept (with a NULL rating) and the test fails, which is what a quality gate should do.

`driver_id` is taken from the ride side (`r.driver_id`, not `d.driver_id`), because the `relationships` test ignores NULLs.

## Q9 – Macro or variable for the rating bracket?

A macro. A variable holds a single value (like `start_date`), but the rating bracket is logic: a `CASE` expression that takes a column as input and returns a label (`below 4.5` / `4.5-4.8` / `above 4.8`). A macro lets us write that logic once and reuse it on any column.

The macro handles `NULL` first (`unknown`), so a ride with a missing driver is not wrongly labelled `above 4.8`.

## Q10 – Changing a rating, then running `fact_rides` without `--full-refresh`

**Test:** driver 3's rating changed from 4.9 to 4.2 in `raw.raw_drivers`, then `dbt snapshot` and `dbt run --select fact_rides`.

**Result:** 19 of driver 3's 20 rides still showed **4.9 (the old rating)**. Only 1 showed 4.2, because it was the latest ride in the table and the `>=` gate reprocessed it.

**Why:** `fact_rides` is incremental, so each run only processes rides with `requested_at >= max(requested_at)` already in the table. Old rides are never re-read, so their rating stays frozen at the value it had when they were inserted.

**Fix:** the single flag `--full-refresh` (`dbt run --select fact_rides --full-refresh`) rebuilds the whole table, and all 20 rides then showed 4.2.

**Trade-off:** because the intermediate model joins on the *current* snapshot version, after a full refresh every ride shows today's rating, not the rating at ride time.

## Q12 – Inserting a ride with a non-existent driver

**Test:** inserted `ride_ghost_test` with `driver_id = 999` into `raw.raw_ride_events`, rebuilt `fact_rides`, ran `dbt test`.

**Result:** on the marts, **only `relationships_fact_rides_driver_id__driver_id__ref_snap_drivers_` failed** (FAIL 1). `unique` / `not_null` on `ride_id` and the zone relationships still passed. The source test `source_relationships_raw_raw_ride_events_driver_id` also failed, because a relationship test exists on the raw source too, so the bad row is caught at both the entry point and the mart.

This proves the LEFT JOIN is right: the ghost ride reached `fact_rides` (with `rating_bracket = 'unknown'`) and the test caught it. With an INNER JOIN the ride would have been dropped and the mart test would have passed.

**Cleanup:** deleting the row from raw was not enough, because an incremental merge inserts and updates but never deletes, so `fact_rides` needed `--full-refresh` again.

## Q14 – Is the ephemeral model in the lineage graph?

Yes. `int_rides_enriched` appears in the `dbt docs` lineage graph between `stg_ride_events` / `snap_drivers` / `stg_vehicles` and `fact_rides`, because the graph is built from the `ref()` dependencies in the code (`manifest.json`), not from what exists in the database.

It has no catalog information (no column types, no row count), because `catalog.json` is read from Postgres and no table exists: dbt injects the model as a CTE inside `fact_rides`. That is also why `dbt run` reports "Found 9 models" but builds only 8.

## Proof it runs

```text
dbt run   ->  Done. PASS=8 WARN=0 ERROR=0 SKIP=0 NO-OP=0 REUSED=0 TOTAL=8
dbt test  ->  Done. PASS=27 WARN=0 ERROR=0 SKIP=0 NO-OP=0 REUSED=0 TOTAL=27
```
