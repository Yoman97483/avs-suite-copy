-- AVS is a virtual stop for this report, not a schedulable client.
create table private.caroline_km_settings (
  singleton boolean primary key default true check (singleton),
  employee_id uuid not null
);

insert into private.caroline_km_settings (employee_id)
values ((select id from public.employees where lower(email) = 'carolola974@gmail.com'
  and lower(first_name) = 'caroline' and lower(last_name) = 'tuduri'));

create table private.caroline_km_route_cache (
  from_gps text not null,
  to_gps text not null,
  distance_km numeric check (distance_km >= 0),
  request_id bigint,
  requested_at timestamptz not null default now(),
  primary key (from_gps, to_gps)
);

create table private.caroline_km_monthly_mail (
  month_start date primary key,
  request_id bigint not null,
  queued_at timestamptz not null default now()
);

create view private.caroline_km_trips as
with ordered_visits as (
  select i.date, i.client_id,
         row_number() over day_order as step,
         lead(i.client_id) over day_order as next_client_id
  from public.interventions i
  join private.caroline_km_settings s on s.employee_id = i.employee_id
  join public.interventions_progress_admin v on v.id = i.id
  where i.client_id is not null
    and i.date <= (now() at time zone 'Indian/Reunion')::date
    and v.fait in ('fait', 'valid' || chr(233))
  window day_order as (
    partition by i.date order by coalesce(
      i.actual_start, (i.date + i.start_time_planned) at time zone 'Indian/Reunion'
    ), i.start_time_planned, i.id
  )
), legs as (
  select date, 0::bigint as step, null::uuid as from_id, client_id as to_id
  from ordered_visits where step = 1
  union all
  select date, step, client_id, next_client_id
  from ordered_visits where client_id is distinct from next_client_id
), endpoints as (
  select l.*,
    case when l.from_id is null then 'AVS' else a.name end as departure,
    case when l.to_id is null then 'AVS' else b.name end as arrival,
    case when l.from_id is null then '-21.274299,55.447326'
      when ah.client_id is not null then ah.latitude::text || ',' || ah.longitude::text
      else a.latitude::text || ',' || a.longitude::text end as from_gps,
    case when l.to_id is null then '-21.274299,55.447326'
      when bh.client_id is not null then bh.latitude::text || ',' || bh.longitude::text
      else b.latitude::text || ',' || b.longitude::text end as to_gps,
    history.distance_km as existing_km
  from legs l
  left join public.clients a on a.id = l.from_id
  left join public.clients b on b.id = l.to_id
  left join lateral (
    select h.client_id, h.latitude, h.longitude from public.client_coordinate_history h
    where h.client_id = l.from_id and l.date >= h.valid_from
      and (h.valid_until is null or l.date <= h.valid_until)
    order by h.valid_from desc limit 1
  ) ah on true
  left join lateral (
    select h.client_id, h.latitude, h.longitude from public.client_coordinate_history h
    where h.client_id = l.to_id and l.date >= h.valid_from
      and (h.valid_until is null or l.date <= h.valid_until)
    order by h.valid_from desc limit 1
  ) bh on true
  left join lateral (
    select h.distance_km from public.client_distance_history h
    where l.from_id is not null and l.to_id is not null
      and h.client_a_id = least(l.from_id, l.to_id)
      and h.client_b_id = greatest(l.from_id, l.to_id)
      and h.valid_from <= l.date and (h.valid_until is null or l.date <= h.valid_until)
    order by h.valid_from desc limit 1
  ) history on true
)
select e.date, e.step, date_trunc('week', e.date::timestamp)::date as week_start,
       e.departure, e.arrival, e.from_gps, e.to_gps,
       coalesce(e.existing_km,
         case when e.from_gps = e.to_gps then 0::numeric else cache.distance_km end) as km
from endpoints e
left join private.caroline_km_route_cache cache using (from_gps, to_gps);

create view private.caroline_km_months as
select date_trunc('month', date::timestamp)::date as month_start,
       coalesce(sum(km), 0::numeric) as km,
       count(*) filter (where km is null) as missing,
       jsonb_agg(jsonb_build_object('date', date, 'week_start', week_start,
         'step', step, 'departure', departure, 'arrival', arrival, 'km', km)
         order by date, step) as trips
from private.caroline_km_trips
group by 1;

create function private.caroline_km_amounts(p_km numeric)
returns table (low_estimate numeric, high_estimate numeric, annual_amount numeric)
language sql immutable set search_path = ''
as $$
  select round(p_km * 0.606, 2), round(p_km * 0.340 + 110.83, 2),
    round(case when p_km <= 5000 then p_km * 0.606 else p_km * 0.340 + 1330 end, 2);
$$;

create function public.get_caroline_km_report()
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_result jsonb;
begin
  if auth.uid() is null or private.is_admin() is not true then
    raise insufficient_privilege using message = 'Acces administrateur obligatoire';
  end if;

  with years as (
    select extract(year from m.month_start)::int as year,
           sum(m.km) as km, sum(m.missing) as missing,
           jsonb_agg(jsonb_build_object('month_start', m.month_start, 'km', m.km,
             'missing', m.missing, 'trips', m.trips, 'low_estimate', a.low_estimate,
             'high_estimate', a.high_estimate) order by m.month_start desc) as months
    from private.caroline_km_months m
    cross join lateral private.caroline_km_amounts(m.km) a
    group by 1
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'year', y.year, 'km', y.km, 'missing', y.missing, 'months', y.months,
    'closed', y.year < extract(year from now() at time zone 'Indian/Reunion'),
    'final_amount', case when y.missing = 0
      and y.year < extract(year from now() at time zone 'Indian/Reunion')
      then a.annual_amount end
  ) order by y.year desc), '[]'::jsonb) into v_result
  from years y cross join lateral private.caroline_km_amounts(y.km) a;
  return v_result;
end;
$$;

create function private.sync_caroline_km_routes()
returns integer
language plpgsql set search_path = ''
as $$
declare
  v_route record;
  v_count int := 0;
begin
  if not pg_try_advisory_xact_lock(hashtext('avs_sync_caroline_km_routes')::bigint) then
    return 0;
  end if;

  -- pg_net only starts the HTTP requests once the transaction commits.
  with responses as (
    select c.from_gps, c.to_gps, case when r.status_code = 200
      and r.content_type ilike 'application/json%'
      then (r.content::jsonb)->'distanceKm' end as km
    from private.caroline_km_route_cache c
    join net._http_response r on r.id = c.request_id
    where c.distance_km is null
  )
  update private.caroline_km_route_cache c
  set distance_km = r.km::text::numeric
  from responses r
  where c.from_gps = r.from_gps and c.to_gps = r.to_gps
    and jsonb_typeof(r.km) = 'number';

  for v_route in
    select t.from_gps, t.to_gps
    from private.caroline_km_trips t
    left join private.caroline_km_route_cache c using (from_gps, to_gps)
    where t.km is null and t.from_gps is not null and t.to_gps is not null
      and (c.requested_at is null or c.requested_at < now() - interval '24 hours')
    group by t.from_gps, t.to_gps order by max(t.date) desc, t.from_gps, t.to_gps
    limit 20
  loop
    insert into private.caroline_km_route_cache (from_gps, to_gps, request_id)
    values (v_route.from_gps, v_route.to_gps, net.http_post(
      'https://avs-admin.re/api/google-maps',
      jsonb_build_object('action', 'distance',
        'origin', jsonb_build_object('latitude', split_part(v_route.from_gps, ',', 1),
                                     'longitude', split_part(v_route.from_gps, ',', 2)),
        'destination', jsonb_build_object('latitude', split_part(v_route.to_gps, ',', 1),
                                          'longitude', split_part(v_route.to_gps, ',', 2))),
      '{}'::jsonb, '{"Content-Type":"application/json"}'::jsonb, 12000
    ))
    on conflict (from_gps, to_gps) do update
      set request_id = excluded.request_id, requested_at = excluded.requested_at;
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

create function private.caroline_km_mail_payload(p_month date)
returns jsonb
language sql stable set search_path = ''
as $$
  with entries as (
    select coalesce(m.km, 0::numeric) as km, coalesce(m.missing, 0) as missing,
           coalesce(m.trips, '[]'::jsonb) as trips
    from (values (p_month)) month(month_start)
    left join private.caroline_km_months m using (month_start)
  ), weeks as (
    select t.week_start, string_agg(format('<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>',
      to_char(t.date, 'DD/MM/YYYY'), private.html_escape(t.departure),
      private.html_escape(t.arrival),
      coalesce(replace(to_char(t.km, 'FM999999990.00'), '.', ','), 'Distance manquante')),
      '' order by t.date, t.step) as rows
    from entries e cross join lateral jsonb_to_recordset(e.trips)
      as t(date date, step bigint, week_start date, departure text, arrival text, km numeric)
    group by t.week_start
  )
  select jsonb_build_object(
    'from', jsonb_build_object('email','info@avs-admin.re','name','AVS'),
    'recipients', jsonb_build_array(jsonb_build_object('email','avs.run974@gmail.com','name','AVS')),
    'content', jsonb_build_object(
      'subject', 'Forfait km Caroline - ' || to_char(p_month, 'MM/YYYY'),
      'text_body', 'Le tableau des trajets et des estimations figure dans la version HTML.',
      'html_body', format(
        '<h2>Forfait km Caroline Tuduri - %s</h2><p>Total des distances connues : <strong>%s km</strong></p>'
        || '<p>Estimation si le total annuel est de 5 000 km ou moins : <strong>%s &euro;</strong><br>'
        || 'Estimation si le total annuel d&eacute;passe 5 000 km : <strong>%s &euro;</strong></p>%s'
        || '<p>AVS : 4 chemin des Pamplemousses, 97450 Saint-Louis.</p>'
        || '<p>Distances routi&egrave;res estim&eacute;es, non relev&eacute;es au compteur.</p>%s',
        to_char(p_month, 'MM/YYYY'),
        replace(to_char(e.km, 'FM999999990.00'), '.', ','),
        replace(to_char(a.low_estimate, 'FM999999990.00'), '.', ','),
        replace(to_char(a.high_estimate, 'FM999999990.00'), '.', ','),
        case when e.missing > 0 then format(
          '<p>Bilan provisoire : %s trajet(s) sans distance, non inclus dans les montants.</p>',
          e.missing) else '' end,
        coalesce((select string_agg(format(
          '<h3>Semaine du %s au %s</h3><table border="1" cellpadding="5"><thead><tr>'
          || '<th>Date</th><th>D&eacute;part</th><th>Arriv&eacute;e</th><th>Distance (km)</th>'
          || '</tr></thead><tbody>%s</tbody></table>',
          to_char(week_start, 'DD/MM/YYYY'), to_char(week_start + 6, 'DD/MM/YYYY'), rows),
          '' order by week_start) from weeks), '<p>Aucun trajet sur ce mois.</p>')
      )
    )
  )
  from entries e cross join lateral private.caroline_km_amounts(e.km) a;
$$;

create function private.send_caroline_km_monthly_mail()
returns text
language plpgsql set search_path = ''
as $$
declare
  v_today date := (now() at time zone 'Indian/Reunion')::date;
  v_month date := date_trunc('month', (v_today - 1)::timestamp)::date;
  v_key text;
begin
  if extract(day from v_today) <> 1 then return 'Hors cloture mensuelle'; end if;
  perform pg_advisory_xact_lock(hashtext('avs_send_caroline_km_monthly_mail')::bigint);
  if exists (select 1 from private.caroline_km_monthly_mail where month_start = v_month) then
    return 'Envoi deja en file';
  end if;
  v_key := private.ahasend_api_key();
  if nullif(v_key, '') is null then raise exception 'Cle AhaSend indisponible'; end if;

  insert into private.caroline_km_monthly_mail (month_start, request_id)
  values (v_month, net.http_post(
    'https://api.ahasend.com/v1/email/send', private.caroline_km_mail_payload(v_month),
    '{}'::jsonb, jsonb_build_object('X-Api-Key', v_key, 'Content-Type', 'application/json'),
    10000
  ));
  return 'Envoi en file';
end;
$$;

revoke all on private.caroline_km_settings, private.caroline_km_route_cache, private.caroline_km_monthly_mail,
  private.caroline_km_trips, private.caroline_km_months from public, anon, authenticated;
revoke all on function private.caroline_km_amounts(numeric),
  private.sync_caroline_km_routes(), private.caroline_km_mail_payload(date),
  private.send_caroline_km_monthly_mail(), public.get_caroline_km_report()
  from public, anon, authenticated;
grant execute on function public.get_caroline_km_report() to authenticated;

select cron.schedule('avs_caroline_km_routes', '*/5 * * * *',
  'select private.sync_caroline_km_routes();');
-- 22:00 UTC on the last day is 02:00 the first of the month in Reunion.
select cron.schedule('avs_caroline_km_monthly_mail', '0 22 28-31 * *',
  'select private.send_caroline_km_monthly_mail();');

notify pgrst, 'reload schema';
