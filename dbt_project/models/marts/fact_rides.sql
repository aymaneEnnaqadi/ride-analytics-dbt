{{ config(
    materialized='incremental',
    unique_key='ride_id',
    incremental_strategy='merge'
) }}

select *
from {{ ref('int_rides_enriched') }}

{% if is_incremental() %}
where requested_at >= (select max(requested_at) from {{ this }})
{% endif %}