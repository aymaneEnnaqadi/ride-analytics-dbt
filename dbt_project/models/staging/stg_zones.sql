select
    zone_id::integer                as zone_id,
    zone_name::varchar              as zone_name,
    city::varchar                   as zone_city
from {{ source('raw', 'raw_zones') }}
