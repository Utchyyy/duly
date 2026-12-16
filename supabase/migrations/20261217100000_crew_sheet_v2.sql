-- Crew sheet, second round (from a day of real use at a gym site):
--  1. The crew can change the cleaning method for one area for the day (clean to hoover, and so on).
--  2. A skipped area carries a reason code as well as the crew's words, so skips can be counted and planned around.
--  3. One end-of-day report per visit, worked out in SQL from ticks, photos and the day's changes.
--  4. Photos on a disputed job, or one with an unresolved complaint, are never removed by the retention job.

-- 1 and 2: columns and checks.
alter table public.visit_area_edits
  add column method text check (method is null or method in ('scrub', 'wash', 'clean', 'mop', 'hoover')),
  add column reason_code text check (reason_code is null or reason_code in
    ('next_visit', 'not_accessible', 'equipment_fault', 'not_needed', 'out_of_time', 'safety', 'supplies', 'other'));

-- Skips made before the codes existed: sort them by their words ("move to tomorrow" is the next visit).
update public.visit_area_edits
   set reason_code = case when reason ~* 'tomorrow|next visit|later|another day' then 'next_visit' else 'other' end
 where kind = 'skip' and reason_code is null;

alter table public.visit_area_edits drop constraint visit_area_edits_kind_check;
alter table public.visit_area_edits drop constraint visit_area_edits_check;
alter table public.visit_area_edits add constraint visit_area_edits_kind_check check (kind in ('skip', 'rename', 'add', 'method'));
alter table public.visit_area_edits add constraint visit_area_edits_check check (
     (kind = 'skip' and reason is not null and length(btrim(reason)) > 0)
  or (kind = 'rename' and name is not null)
  or (kind = 'add' and name is not null and group_id is not null)
  or (kind = 'method' and method is not null));

create function private.skip_reason_label(p_code text)
returns text language sql immutable set search_path = ''
as $$
  select case p_code
    when 'next_visit' then 'Left for the next visit'
    when 'not_accessible' then 'Closed or not accessible'
    when 'equipment_fault' then 'Equipment or fitting out of order'
    when 'not_needed' then 'Already clean, not needed today'
    when 'out_of_time' then 'Ran out of time'
    when 'safety' then 'Not safe to do now'
    when 'supplies' then 'Missing supplies or equipment'
    else 'Other' end;
$$;
revoke execute on function private.skip_reason_label(text) from public, anon, authenticated;

-- The same function, with a method and a reason code. (The old signature goes: the app now sends the new one.)
drop function public.edit_visit_area(uuid, text, text, text, text, text);
create function public.edit_visit_area(p_job uuid, p_kind text, p_item text default null, p_name text default null, p_reason text default null,
                                       p_group text default null, p_method text default null, p_code text default null)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  v_name text := nullif(btrim(coalesce(p_name, '')), ''); v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_item text := p_item; v_method text := lower(nullif(btrim(coalesce(p_method, '')), '')); v_code text := nullif(btrim(coalesce(p_code, '')), '');
begin
  if not private.can_see_job(p_job) then raise exception 'Job not found'; end if;
  if not private.can_edit_visit_checklist(p_job) then
    raise exception 'The checklist can be changed by the crew while the visit is in progress';
  end if;
  if p_kind not in ('skip', 'rename', 'add', 'undo', 'method') then raise exception 'Unknown change'; end if;

  if p_kind = 'add' then
    if v_name is null then raise exception 'Say what to add'; end if;
    if not exists (select 1 from private.job_base_rows(p_job) r where r.group_id = p_group) then raise exception 'Choose a part of the site from today''s list'; end if;
    if v_method is not null and v_method not in ('scrub', 'wash', 'clean', 'mop', 'hoover') then raise exception 'Unknown cleaning method'; end if;
    insert into public.visit_area_edits (job_id, kind, item_id, group_id, name, reason, method, created_by)
      values (p_job, 'add', 'x' || replace(gen_random_uuid()::text, '-', ''), p_group, left(v_name, 120), left(v_reason, 300), v_method, (select auth.uid()));
    return;
  end if;

  if v_item is null then raise exception 'Choose an area'; end if;
  if p_kind = 'undo' then
    if exists (select 1 from public.plan_results pr where pr.job_id = p_job and pr.plan_item_id = v_item and pr.verdict is not null) then
      raise exception 'The client has already checked this area';
    end if;
    delete from public.visit_area_edits where job_id = p_job and item_id = v_item;
    if v_item like 'x%' then delete from public.plan_results where job_id = p_job and plan_item_id = v_item; end if;
    return;
  end if;

  -- skip, reword or change method: the area must be one of today's (scheduled or added)
  if not exists (select 1 from private.job_base_rows(p_job) r where r.item_id = v_item)
     and not exists (select 1 from public.visit_area_edits e where e.job_id = p_job and e.item_id = v_item and e.kind = 'add') then
    raise exception 'That area is not on this visit''s checklist';
  end if;

  if p_kind = 'method' then
    if v_method is null or v_method not in ('scrub', 'wash', 'clean', 'mop', 'hoover') then raise exception 'Choose scrub, wash, clean, mop or hoover'; end if;
    if exists (select 1 from public.visit_area_edits e where e.job_id = p_job and e.item_id = v_item and e.kind = 'skip') then
      raise exception 'Put this area back before changing how it is cleaned';
    end if;
    insert into public.visit_area_edits (job_id, kind, item_id, method, created_by) values (p_job, 'method', v_item, v_method, (select auth.uid()))
      on conflict (job_id, item_id) do update set method = excluded.method, created_by = excluded.created_by;
    return;
  end if;

  if p_kind = 'rename' then
    if v_name is null then raise exception 'Give the new wording'; end if;
    if exists (select 1 from public.visit_area_edits e where e.job_id = p_job and e.item_id = v_item and e.kind = 'add') then
      update public.visit_area_edits set name = left(v_name, 120) where job_id = p_job and item_id = v_item;
    else
      insert into public.visit_area_edits (job_id, kind, item_id, name, reason, created_by) values (p_job, 'rename', v_item, left(v_name, 120), left(v_reason, 300), (select auth.uid()))
        on conflict (job_id, item_id) do update set kind = 'rename', name = excluded.name, reason = excluded.reason, created_by = excluded.created_by;
    end if;
    return;
  end if;

  -- skip: a reason code, and the crew's own words when the code is "other"
  if v_code is null then raise exception 'Say why this area is being skipped'; end if;
  if v_code not in ('next_visit', 'not_accessible', 'equipment_fault', 'not_needed', 'out_of_time', 'safety', 'supplies', 'other') then raise exception 'Unknown reason'; end if;
  if v_code = 'other' and v_reason is null then raise exception 'Say why this area is being skipped'; end if;
  if exists (select 1 from public.visit_area_edits e where e.job_id = p_job and e.item_id = v_item and e.kind = 'add') then
    raise exception 'Remove an added area instead of skipping it';
  end if;
  if exists (select 1 from public.plan_results pr where pr.job_id = p_job and pr.plan_item_id = v_item and pr.done) then
    raise exception 'Untick this area before skipping it';
  end if;
  if (select count(*) from private.job_planned_rows(p_job)) <= 1 then
    raise exception 'At least one area must stay on the checklist';
  end if;
  insert into public.visit_area_edits (job_id, kind, item_id, reason, reason_code, created_by)
    values (p_job, 'skip', v_item, left(coalesce(v_reason, private.skip_reason_label(v_code)), 300), v_code, (select auth.uid()))
    on conflict (job_id, item_id) do update set kind = 'skip', name = null, method = null, reason = excluded.reason, reason_code = excluded.reason_code, created_by = excluded.created_by;
end;
$$;
revoke execute on function public.edit_visit_area(uuid, text, text, text, text, text, text, text) from public, anon;
grant execute on function public.edit_visit_area(uuid, text, text, text, text, text, text, text) to authenticated;

-- Every recorded tick and photo of a visit with its time: the raw material of the report.
create function private.day_activity(p_job uuid)
returns table (what text, item text, grp text, at timestamptz)
language sql stable security definer set search_path = ''
as $$
  select 'tick'::text, r.plan_item_id, null::text, r.done_at from public.plan_results r where r.job_id = p_job and r.done and r.done_at is not null
  union all
  select e.kind::text, e.plan_item_id, e.area_id, coalesce(e.taken_at, e.created_at) from public.evidence e where e.job_id = p_job;
$$;
revoke execute on function private.day_activity(uuid) from public, anon, authenticated;

-- 3: the end-of-day report. For the visit's crew, its vendor's staff and Duly; never for the client (it holds the crew's working pattern).
-- Everything is a measure of what was recorded: no pay, no price, no names.
create function public.visit_day_report(p_job uuid)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  j public.jobs; v_day text; v_parts jsonb; v_gaps jsonb; v_skips jsonb; v_methods jsonb; v_totals jsonb; v_flags jsonb := '[]';
  v_first timestamptz; v_last timestamptz; v_in timestamptz; v_gap_min integer; v_span integer; v_quick integer; v_nophoto integer; v_over integer;
begin
  select * into j from public.jobs where id = p_job;
  if not found or not (private.can_work_job(p_job) or private.is_platform_admin()) then raise exception 'Job not found'; end if;
  v_day := private.job_weekday(p_job);

  select min(at), max(at) into v_first, v_last from private.day_activity(p_job);
  select min(e.at) into v_in from public.job_events e where e.job_id = p_job and e.kind = 'check_in';

  with base as (select * from private.job_base_rows(p_job)),
  rows as (select * from private.job_planned_rows(p_job)),
  grp as (select group_id, min(group_name) as gname, min(section_name) as sname from (select group_id, group_name, section_name from base union all select group_id, group_name, section_name from rows) u group by group_id),
  ticks as (select r.group_id, count(*) filter (where d.at is not null) as done, count(*) as planned, min(d.at) as first_tick, max(d.at) as last_tick
              from rows r left join private.day_activity(p_job) d on d.what = 'tick' and d.item = r.item_id group by r.group_id),
  pics as (select a.grp as group_id, count(*) filter (where a.what = 'photo_before') as before_n, count(*) filter (where a.what = 'photo_after') as after_n,
                  min(a.at) as first_pic, max(a.at) as last_pic
             from private.day_activity(p_job) a where a.what in ('photo_before', 'photo_after') group by a.grp),
  skips as (select b.group_id, count(*) as skipped from public.visit_area_edits e join base b on b.item_id = e.item_id where e.job_id = p_job and e.kind = 'skip' group by b.group_id),
  parts as (
    select g.group_id, g.gname, g.sname, coalesce(t.planned, 0) planned, coalesce(t.done, 0) done, coalesce(s.skipped, 0) skipped,
           coalesce(p.before_n, 0) before_n, coalesce(p.after_n, 0) after_n,
           least(t.first_tick, p.first_pic) first_at, greatest(t.last_tick, p.last_pic) last_at
      from grp g left join ticks t using (group_id) left join pics p using (group_id) left join skips s using (group_id))
  select coalesce(jsonb_agg(jsonb_build_object(
           'group_id', group_id, 'section', sname, 'name', gname, 'tasks_planned', planned, 'tasks_done', done, 'tasks_skipped', skipped,
           'before_photos', before_n, 'after_photos', after_n, 'first_at', first_at, 'last_at', last_at,
           'minutes', case when first_at is not null and last_at is not null then round(extract(epoch from (last_at - first_at)) / 60)::integer end,
           'complete', (planned > 0 and done >= planned and after_n > 0),
           'needs_photo', (planned > 0 and done >= planned and after_n = 0))
         order by first_at nulls last, sname, gname), '[]')
    into v_parts from parts where planned > 0 or skipped > 0;

  -- Idle stretches: more than 30 minutes with no tick or photo.
  select coalesce(jsonb_agg(jsonb_build_object('from', prev_at, 'to', at, 'minutes', round(extract(epoch from (at - prev_at)) / 60)::integer) order by at), '[]'),
         coalesce(sum(round(extract(epoch from (at - prev_at)) / 60)::integer), 0)
    into v_gaps, v_gap_min
    from (select at, lag(at) over (order by at) prev_at from private.day_activity(p_job)) x where prev_at is not null and at - prev_at > interval '30 minutes';

  select coalesce(jsonb_agg(jsonb_build_object('item_id', e.item_id, 'name', coalesce(b.item_name, e.name), 'section', b.section_name, 'part', b.group_name,
                                               'code', e.reason_code, 'reason', e.reason) order by e.created_at), '[]')
    into v_skips from public.visit_area_edits e left join private.job_base_rows(p_job) b on b.item_id = e.item_id where e.job_id = p_job and e.kind = 'skip';

  select coalesce(jsonb_agg(jsonb_build_object('item_id', e.item_id, 'name', coalesce(e.name, b.item_name), 'part', coalesce(b.group_name, ''), 'to', e.method,
           'from', (select a -> 'days' ->> v_day from jsonb_array_elements(coalesce(private.job_workplan(p_job) -> 'sections', '[]')) s,
                           jsonb_array_elements(coalesce(s -> 'subsections', '[]')) ss, jsonb_array_elements(coalesce(ss -> 'areas', '[]')) a
                     where a ->> 'id' = e.item_id limit 1)) order by e.created_at), '[]')
    into v_methods from public.visit_area_edits e left join private.job_base_rows(p_job) b on b.item_id = e.item_id where e.job_id = p_job and e.method is not null and e.kind <> 'add';

  select count(*) into v_quick from (select at, lag(at) over (order by at) prev_at from private.day_activity(p_job) where what = 'tick') t where prev_at is not null and at - prev_at < interval '4 seconds';
  select count(*) into v_nophoto from jsonb_array_elements(v_parts) p where (p ->> 'needs_photo')::boolean;
  v_over := case when v_last is not null and j.scheduled_end is not null and v_last > j.scheduled_end then round(extract(epoch from (v_last - j.scheduled_end)) / 60)::integer else 0 end;
  v_span := case when v_first is not null then round(extract(epoch from (v_last - v_first)) / 60)::integer end;

  if v_quick >= 8 then
    v_flags := v_flags || jsonb_build_array(jsonb_build_object('code', 'quick_ticks', 'text', v_quick || ' areas were ticked within a few seconds of the one before. Check that the photos show each one was done.'));
  end if;
  if v_nophoto > 0 then
    v_flags := v_flags || jsonb_build_array(jsonb_build_object('code', 'needs_photo', 'text', v_nophoto || ' task(s) are ticked but have no after photo, so they are not complete.'));
  end if;
  if v_over > 0 then
    v_flags := v_flags || jsonb_build_array(jsonb_build_object('code', 'overran', 'text', 'Work continued ' || v_over || ' minutes past the planned end.'));
  end if;
  if v_gap_min >= 60 then
    v_flags := v_flags || jsonb_build_array(jsonb_build_object('code', 'idle', 'text', 'No ticks or photos for ' || v_gap_min || ' minutes in total across the visit (breaks, travel or work not recorded).'));
  end if;
  if exists (select 1 from jsonb_array_elements(v_skips) s where s ->> 'code' = 'next_visit') then
    v_flags := v_flags || jsonb_build_array(jsonb_build_object('code', 'carry_forward', 'text', 'Areas were left for the next visit: plan them in.'));
  end if;

  select jsonb_build_object(
    'tasks_planned', (select count(*) from private.job_planned_rows(p_job)),
    'tasks_done', (select count(distinct item) from private.day_activity(p_job) where what = 'tick'),
    'skipped', jsonb_array_length(v_skips),
    'added', (select count(*) from public.visit_area_edits where job_id = p_job and kind = 'add'),
    'reworded', (select count(*) from public.visit_area_edits where job_id = p_job and kind = 'rename'),
    'method_changes', jsonb_array_length(v_methods),
    'photos_before', (select count(*) from private.day_activity(p_job) where what = 'photo_before'),
    'photos_after', (select count(*) from private.day_activity(p_job) where what = 'photo_after'))
    into v_totals;

  return jsonb_build_object(
    'status', j.status, 'weekday', v_day, 'scheduled_start', j.scheduled_start, 'scheduled_end', j.scheduled_end,
    'planned_minutes', private.job_planned_minutes(p_job), 'checked_in_at', v_in, 'first_activity', v_first, 'last_activity', v_last,
    'span_minutes', v_span, 'idle_minutes', v_gap_min, 'active_minutes', case when v_span is not null then greatest(v_span - v_gap_min, 0) end,
    'overran_minutes', v_over, 'totals', v_totals, 'parts', v_parts, 'gaps', v_gaps, 'skipped', v_skips, 'method_changes', v_methods, 'flags', v_flags);
end;
$$;
revoke execute on function public.visit_day_report(uuid) from public, anon;
grant execute on function public.visit_day_report(uuid) to authenticated;

-- 4: photos on a disputed job or one with an unresolved complaint are evidence: the retention job leaves them alone.
create function private.photo_on_hold(p_job uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.jobs j where j.id = p_job and j.status = 'disputed')
      or exists (select 1 from public.issues i where i.job_id = p_job and i.status <> 'resolved');
$$;
revoke execute on function private.photo_on_hold(uuid) from public, anon, authenticated;

create or replace function private.storage_due(p_limit integer)
returns table (kind text, id uuid, bucket text, path text)
language plpgsql stable security definer set search_path = ''
as $$
declare r public.data_retention_rules; v_left integer := greatest(p_limit, 0); n integer;
begin
  select * into r from public.data_retention_rules where key = 'evidence_photos' and enabled and action = 'delete_files';
  if found and v_left > 0 then
    return query select 'photo'::text, e.id, 'evidence'::text, e.storage_path::text from public.evidence e
      where e.file_removed_at is null and coalesce(e.taken_at, e.created_at) < now() - make_interval(months => r.months)
        and not private.photo_on_hold(e.job_id)
      order by coalesce(e.taken_at, e.created_at), e.id limit v_left;
    get diagnostics n = row_count;
    v_left := v_left - n;
  end if;
  select * into r from public.data_retention_rules where key = 'orphan_files' and enabled and action = 'delete_files';
  if found and v_left > 0 then
    return query select 'orphan'::text, null::uuid, f.bucket, f.path from private.orphan_files(r.months) f order by f.bucket, f.path limit v_left;
  end if;
end;
$$;

create or replace function public.worker_storage_finish(p_photo_ids uuid[], p_orphans integer, p_failed integer)
returns void language plpgsql security definer set search_path = ''
as $$
declare r public.data_retention_rules; n integer := 0;
begin
  select * into r from public.data_retention_rules where key = 'evidence_photos' and enabled and action = 'delete_files';
  if found and cardinality(coalesce(p_photo_ids, '{}')) > 0 then
    update public.evidence set file_removed_at = now()
     where id = any (p_photo_ids) and file_removed_at is null and coalesce(taken_at, created_at) < now() - make_interval(months => r.months)
       and not private.photo_on_hold(job_id);
    get diagnostics n = row_count;
  end if;
  if n > 0 then insert into public.data_retention_runs (rule_key, action, rows_affected) values ('evidence_photos', 'delete_files', n); end if;
  if coalesce(p_orphans, 0) > 0 and exists (select 1 from public.data_retention_rules where key = 'orphan_files' and enabled and action = 'delete_files') then
    insert into public.data_retention_runs (rule_key, action, rows_affected) values ('orphan_files', 'delete_files', p_orphans);
  end if;
  if coalesce(p_failed, 0) > 0 then
    insert into public.data_retention_runs (rule_key, action, rows_affected, note) values ('storage_job', 'delete_files', 0, left(p_failed || ' file(s) could not be removed and will be tried again', 300));
  end if;
end;
$$;
