alter table public.interventions
  add column is_one_off boolean not null default false;

create function private.duplicate_eligible_week_interventions(
  p_monday date, p_only_source uuid
)
returns integer
language plpgsql
set search_path = ''
as $$
declare
  v_inserted integer;
begin
  -- Serialize copying with a simultaneous change of the source's one-off flag.
  with sources as materialized (
    select i.id, i.client_id, i.employee_id, i.date, i.start_time_planned,
           i.end_time_planned, i.notes
    from public.interventions i
    where i.date >= p_monday and i.date < p_monday + 7 and not i.is_one_off
      and (p_only_source is null or i.id = p_only_source)
    order by i.id
    for no key update
  )
  insert into public.interventions (
    client_id, employee_id, date, start_time_planned, end_time_planned,
    notes, status, saved, duplicated_from_intervention_id
  )
  select s.client_id, s.employee_id, s.date + 7, s.start_time_planned, s.end_time_planned,
         s.notes, 'planned', false, s.id
  from sources s
  where not exists (
    select 1 from public.intervention_duplication_skips skip
    where skip.source_intervention_id = s.id and skip.employee_id = s.employee_id
      and skip.target_date = s.date + 7
  )
  and not exists (
    select 1 from public.interventions i
    where i.duplicated_from_intervention_id = s.id and i.employee_id = s.employee_id
      and i.date = s.date + 7
  )
  and not exists (
    select 1 from public.interventions i
    where i.employee_id = s.employee_id and i.date = s.date + 7
      and i.start_time_planned = s.start_time_planned and i.end_time_planned = s.end_time_planned
  )
  on conflict do nothing;

  get diagnostics v_inserted = row_count;
  return v_inserted;
end;
$$;

create or replace function private.duplicate_current_week_interventions(p_source_monday date default null)
returns integer
language sql
security invoker
set search_path = ''
as $$
  select private.duplicate_eligible_week_interventions(
    coalesce(date_trunc('week', p_source_monday::timestamp)::date,
      date_trunc('week', now() at time zone 'Indian/Reunion')::date), null
  );
$$;

create or replace function private.duplicate_new_current_week_intervention()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_monday date := date_trunc('week', now() at time zone 'Indian/Reunion')::date;
begin
  if new.is_one_off or (tg_op = 'INSERT' and new.duplicated_from_intervention_id is not null)
    or new.date < v_monday or new.date >= v_monday + 7 then
    return new;
  end if;

  if tg_op = 'UPDATE' and auth.uid() is not null and private.is_admin() is not true then
    raise insufficient_privilege using message = 'Action reservee a un administrateur.';
  end if;

  perform private.duplicate_eligible_week_interventions(v_monday, new.id);
  return new;
end;
$$;

create function private.remove_unstarted_copy_of_one_off_intervention()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  -- Lock before checking for pointages or descendants: both foreign keys cascade on delete.
  perform 1 from public.interventions i
  where i.duplicated_from_intervention_id = new.id
  order by i.id for update;

  delete from public.interventions i
  where i.duplicated_from_intervention_id = new.id
    and i.status = 'planned' and not coalesce(i.saved, false)
    and i.actual_start is null and i.actual_end is null
    and i.actual_duration_min is null and i.completed_at is null
    and not exists (select 1 from public.pointages p where p.intervention_id = i.id)
    and not exists (select 1 from public.interventions child where child.duplicated_from_intervention_id = i.id);
  return new;
end;
$$;

create trigger interventions_remove_copy_when_one_off
after update of is_one_off on public.interventions
for each row when (new.is_one_off and not old.is_one_off)
execute function private.remove_unstarted_copy_of_one_off_intervention();

create trigger interventions_resume_copy_when_recurring
after update of is_one_off on public.interventions
for each row when (old.is_one_off and not new.is_one_off)
execute function private.duplicate_new_current_week_intervention();

revoke all on function private.duplicate_eligible_week_interventions(date, uuid),
  private.duplicate_current_week_interventions(date),
  private.duplicate_new_current_week_intervention(),
  private.remove_unstarted_copy_of_one_off_intervention()
  from public, anon, authenticated;

notify pgrst, 'reload schema';
