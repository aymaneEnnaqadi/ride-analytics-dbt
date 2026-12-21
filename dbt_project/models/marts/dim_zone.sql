-- models/marts/dim_zone.sql
select
    zone_id,
    zone_name,
    zone_city
from {{ ref('stg_zones') }}