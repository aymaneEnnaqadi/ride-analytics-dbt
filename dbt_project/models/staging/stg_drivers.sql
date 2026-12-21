select
    driver_id::integer              as driver_id,
    driver_name::varchar            as driver_name,
    phone::varchar                  as phone_number,
    city::varchar                   as driver_city,
    rating::numeric(3,2)            as driver_rating,
    joined_date::date               as joined_on
from {{ source('raw', 'raw_drivers') }}
