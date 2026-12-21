select
    vehicle_id::integer             as vehicle_id,
    driver_id::integer              as driver_id,
    make::varchar                   as vehicle_make,
    model::varchar                  as vehicle_model,
    plate_number::varchar           as plate_number,
    vehicle_type::varchar           as vehicle_type
from {{ source('raw', 'raw_vehicles') }}

