-- Run inside a rolled-back transaction. Never call the mail sender here.
do $$
declare
  v_html text;
  v_report jsonb;
  v_admin uuid;
begin
  if not exists (
    select 1 from private.caroline_km_amounts(120)
    where low_estimate = 72.72 and high_estimate = 151.63
  ) or not exists (
    select 1 from private.caroline_km_amounts(5000) where annual_amount = 3030
  ) or not exists (
    select 1 from private.caroline_km_amounts(5001) where annual_amount = 3030.34
  ) then raise exception 'Incorrect mileage amounts'; end if;

  if not exists (select 1 from private.caroline_km_trips)
    or exists (
      select 1 from private.caroline_km_trips
      group by date
      having count(*) filter (where departure = 'AVS') <> 1
        or count(*) filter (where arrival = 'AVS') <> 1
        or min(step) filter (where departure = 'AVS') <> min(step)
        or max(step) filter (where arrival = 'AVS') <> max(step)
    )
    or exists (
      select 1 from private.caroline_km_trips
      where extract(isodow from week_start) <> 1 or date not between week_start and week_start + 6
    )
  then raise exception 'Incorrect daily legs or week grouping'; end if;

  if exists (
    select 1 from private.caroline_km_months m
    cross join lateral jsonb_to_recordset(m.trips) t(date date)
    where t.date < m.month_start or t.date >= m.month_start + interval '1 month'
  ) then raise exception 'Month boundary double-counts trips'; end if;

  if not exists (
    select 1 from private.caroline_km_months
    where month_start = date_trunc('month', now() at time zone 'Indian/Reunion')::date
  ) then raise exception 'Missing current month'; end if;

  select private.caroline_km_mail_payload(
    max(month_start) filter (where jsonb_array_length(trips) > 0))->'content'->>'html_body'
    into v_html from private.caroline_km_months;
  if v_html is null or v_html not like '%<table%'
    or v_html not like '%Pamplemousses%' or v_html not like '%5 000 km%'
    or v_html like '%non relev&eacute;es au compteur%'
  then raise exception 'Incorrect mail format'; end if;

  if has_function_privilege('anon', 'public.get_caroline_km_report()', 'EXECUTE')
    or has_table_privilege('authenticated', 'private.caroline_km_trips', 'SELECT')
  then raise exception 'Mileage data is exposed'; end if;

  perform set_config('request.jwt.claim.sub',
    (select employee_id::text from private.caroline_km_settings), true);
  begin
    perform public.get_caroline_km_report();
    raise exception 'Report was accessible to an employee';
  exception when insufficient_privilege then null;
  end;

  select id into strict v_admin from auth.users where lower(email) = 'avs.run974@gmail.com';
  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  perform set_config('request.jwt.claims', jsonb_build_object('sub',v_admin,'email','avs.run974@gmail.com')::text, true);
  select public.get_caroline_km_report() into v_report;
  if jsonb_array_length(v_report) < 1 or exists (
    select 1 from jsonb_array_elements(v_report) y
    where (not (y->>'closed')::boolean or (y->>'missing')::int > 0) and y->>'final_amount' is not null
  ) then raise exception 'Incorrect annual report'; end if;
end;
$$;
