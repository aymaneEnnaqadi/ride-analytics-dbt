with rides as (
    select * from {{ ref('stg_ride_events') }}
),

drivers as (
    select * from {{ ref('snap_drivers') }}
),

vehicles as (
    select * from {{ ref('stg_vehicles') }}
)

select
    r.ride_id,
    r.driver_id,                          -- rule 3
    v.vehicle_id,
    r.pickup_zone_id,
    r.dropoff_zone_id,
    r.distance_km,
    r.fare_amount,
    r.requested_at,
    d.rating        as driver_rating,
    {{ rating_bracket('d.rating') }} as rating_bracket,
    v.vehicle_type
from rides r
left join drivers d
    on r.driver_id = d.driver_id
   and d.dbt_valid_to is null           -- rule 2: current snapshot version only
left join vehicles v
    on r.driver_id = v.driver_id