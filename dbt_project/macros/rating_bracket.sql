{# Classify a driver rating into a bracket.
   NULL first: a ride whose driver is missing (LEFT JOIN) must not land in "above 4.8". #}
{% macro rating_bracket(column_name) %}
    case
        when {{ column_name }} is null then 'unknown'
        when {{ column_name }} < 4.5 then 'below 4.5'
        when {{ column_name }} <= 4.8 then '4.5-4.8'
        else 'above 4.8'
    end
{% endmacro %}
