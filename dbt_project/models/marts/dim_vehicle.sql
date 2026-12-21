
select
    vehicle_id,
    driver_id,
    vehicle_make,
    vehicle_model,
    plate_number,
    vehicle_type
from {{ ref('stg_vehicles') }}


