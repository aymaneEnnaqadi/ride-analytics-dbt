-- Grain: one row per driver per day.
-- running_earnings: cumulative earnings of each driver over time (partition by driver).
-- daily_rank: each driver's rank among all drivers on that day (partition by day).

with daily as (
    select
        driver_id,
        requested_at::date      as ride_date,
        count(*)                as rides,
        sum(fare_amount)        as daily_earnings
    from {{ ref('fact_rides') }}
    group by 1, 2
)

select
    driver_id,
    ride_date,
    rides,
    daily_earnings,
    sum(daily_earnings) over (
        partition by driver_id
        order by ride_date
    )                           as running_earnings,
    rank() over (
        partition by ride_date
        order by daily_earnings desc
    )                           as daily_rank
from daily
order by ride_date, daily_rank
