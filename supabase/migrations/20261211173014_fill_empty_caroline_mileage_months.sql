create or replace view private.caroline_km_months as
with totals as (
  select date_trunc('month', date::timestamp)::date as month_start,
    coalesce(sum(km), 0::numeric) as km,
    count(*) filter (where km is null) as missing,
    jsonb_agg(jsonb_build_object('date', date, 'week_start', week_start,
      'step', step, 'departure', departure, 'arrival', arrival, 'km', km)
      order by date, step) as trips
  from private.caroline_km_trips
  group by 1
), closing as (
  select date_trunc('month', now() at time zone 'Indian/Reunion') as current_month
), calendar as (
  select generate_series(
    coalesce((select min(month_start)::timestamp from totals), current_month),
    current_month, interval '1 month')::date as month_start
  from closing
)
select c.month_start, coalesce(t.km, 0::numeric) as km,
       coalesce(t.missing, 0::bigint) as missing,
       coalesce(t.trips, '[]'::jsonb) as trips
from calendar c left join totals t using (month_start);
