-- Run inside a rolled-back transaction. Start pointages never send email.
do $$
declare
  employee uuid;
  client uuid;
  monday date := date_trunc('week', now() at time zone 'Indian/Reunion')::date;
  future_monday date := monday + 364;
  one_off uuid;
  recurring uuid;
  completed_source uuid;
  started_source uuid;
  started_copy uuid;
  with_descendant uuid;
  intermediate_copy uuid;
  future_one_off uuid;
  future_recurring uuid;
  weekly_inserted integer;
begin
  select id into strict employee from public.employees
  where not hidden_from_admin_list order by id limit 1;
  insert into public.clients(name) values ('One-off schedule fixture') returning id into client;

  insert into public.interventions(client_id,employee_id,date,start_time_planned,end_time_planned,is_one_off)
  values(client,employee,monday,time '01:00:01',time '01:01:01',true) returning id into one_off;
  if exists (select 1 from public.interventions where duplicated_from_intervention_id=one_off) then
    raise exception 'One-off insert created an automatic copy';
  end if;

  update public.interventions set is_one_off=false where id=one_off;
  if not exists (
    select 1 from public.interventions where duplicated_from_intervention_id=one_off and date=monday+7
  ) then raise exception 'Unchecking did not restore recurrence'; end if;
  update public.interventions set is_one_off=true where id=one_off;
  if exists (select 1 from public.interventions where duplicated_from_intervention_id=one_off) then
    raise exception 'Checking did not remove the unstarted copy';
  end if;

  insert into public.interventions(client_id,employee_id,date,start_time_planned,end_time_planned)
  values(client,employee,monday,time '01:02:01',time '01:03:01') returning id into recurring;
  if not exists (
    select 1 from public.interventions where duplicated_from_intervention_id=recurring and date=monday+7 and not is_one_off
  ) then raise exception 'Default recurrence no longer works'; end if;

  insert into public.interventions(client_id,employee_id,date,start_time_planned,end_time_planned)
  values(client,employee,monday,time '01:04:01',time '01:05:01') returning id into completed_source;
  update public.interventions set status='done',saved=true,completed_at=now()
  where duplicated_from_intervention_id=completed_source;
  update public.interventions set is_one_off=true where id=completed_source;
  if not exists (select 1 from public.interventions where duplicated_from_intervention_id=completed_source and saved) then
    raise exception 'A validated copy was incorrectly removed';
  end if;

  insert into public.interventions(client_id,employee_id,date,start_time_planned,end_time_planned)
  values(client,employee,monday,time '01:06:01',time '01:07:01') returning id into started_source;
  select id into strict started_copy from public.interventions where duplicated_from_intervention_id=started_source;
  insert into public.pointages(intervention_id,employee_id,type,timestamp,latitude,longitude)
  values(started_copy,employee,'start',now(),-21.2,55.4);
  update public.interventions set is_one_off=true where id=started_source;
  if not exists (select 1 from public.pointages where intervention_id=started_copy) then
    raise exception 'The copy or its pointage was incorrectly removed';
  end if;

  insert into public.interventions(client_id,employee_id,date,start_time_planned,end_time_planned)
  values(client,employee,monday,time '01:08:01',time '01:09:01') returning id into with_descendant;
  select id into strict intermediate_copy from public.interventions where duplicated_from_intervention_id=with_descendant;
  perform private.duplicate_eligible_week_interventions(monday+7,intermediate_copy);
  update public.interventions set is_one_off=true where id=with_descendant;
  if not exists (select 1 from public.interventions where duplicated_from_intervention_id=intermediate_copy) then
    raise exception 'A later linked intervention was incorrectly removed';
  end if;

  insert into public.interventions(client_id,employee_id,date,start_time_planned,end_time_planned,is_one_off)
  values(client,employee,future_monday,time '01:10:01',time '01:11:01',true) returning id into future_one_off;
  insert into public.interventions(client_id,employee_id,date,start_time_planned,end_time_planned)
  values(client,employee,future_monday,time '01:12:01',time '01:13:01') returning id into future_recurring;
  if exists (select 1 from public.interventions where duplicated_from_intervention_id in (future_one_off,future_recurring)) then
    raise exception 'Future interventions were copied before their week';
  end if;
  weekly_inserted := private.duplicate_current_week_interventions(future_monday);
  if weekly_inserted <> 1
     or exists (select 1 from public.interventions where duplicated_from_intervention_id=future_one_off)
     or not exists (select 1 from public.interventions where duplicated_from_intervention_id=future_recurring and date=future_monday+7)
  then raise exception 'The scheduled duplication did not respect the one-off flag'; end if;
end;
$$;

select set_config('request.jwt.claim.sub',
  (select user_id::text from public.admins order by user_id limit 1), true);
set local role authenticated;

do $$
declare
  employee uuid;
  client uuid;
  source uuid;
  monday date := date_trunc('week', now() at time zone 'Indian/Reunion')::date;
begin
  select id into strict employee from public.employees
  where not hidden_from_admin_list order by id limit 1;
  select id into strict client from public.clients where name='One-off schedule fixture';
  insert into public.interventions(client_id,employee_id,date,start_time_planned,end_time_planned)
  values(client,employee,monday,time '01:14:01',time '01:15:01') returning id into source;
  if not exists (select 1 from public.interventions where duplicated_from_intervention_id=source) then
    raise exception 'Web administrator could not create a recurring intervention';
  end if;
  update public.interventions set is_one_off=true where id=source;
  if not exists (select 1 from public.interventions where id=source and is_one_off)
     or exists (select 1 from public.interventions where duplicated_from_intervention_id=source)
  then raise exception 'Web administrator could not mark the intervention as one-off'; end if;
end;
$$;

reset role;
