-- The day report no longer calls recorded gaps "idle" or measures "active" time: a gap between ticks is not rest (work is ticked in
-- batches and the time between ticks is still work). The report now shows:
--   1. Assumed total work hours: from the start of work to the finish (check-in to check-out, or the first to the last thing recorded).
--   2. That time shared across the tasks and areas done, using the vendor's own minutes for each method (the work schedule's legend),
--      so the split follows the work that was planned, not the moments someone tapped the phone.
--   3. An ergonomic balance: how the assumed time falls across the cleaning methods, and the longest run on one method in the order
--      the areas were ticked. It describes the load; it judges nothing.

-- Each area ticked on the visit, its method for the day, the vendor's minutes for that method, and its share of the total.
create function private.day_effort(p_job uuid, p_total numeric)
returns table (item_id text, group_id text, method text, est integer, tick_at timestamptz, mins numeric)
language sql stable security definer set search_path = ''
as $$
  with lg as (select ws.legend from public.work_schedules ws join public.jobs j on j.quote_id = ws.quote_id and ws.status = 'locked' where j.id = p_job limit 1),
  areas as (
    select a ->> 'id' as id, a -> 'days' ->> private.job_weekday(p_job) as m, coalesce((a ->> 'standard')::boolean, false) as std
      from jsonb_array_elements(coalesce(private.job_workplan(p_job) -> 'sections', '[]')) s,
           jsonb_array_elements(coalesce(s -> 'subsections', '[]')) ss,
           jsonb_array_elements(coalesce(ss -> 'areas', '[]')) a),
  worked as (
    select r.item_id, r.group_id, coalesce(em.method, ar.m, 'clean') as method, coalesce(ar.std, false) as std,
           (select min(d.at) from private.day_activity(p_job) d where d.what = 'tick' and d.item = r.item_id) as tick_at
      from private.job_planned_rows(p_job) r
      left join areas ar on ar.id = r.item_id
      left join public.visit_area_edits em on em.job_id = p_job and em.item_id = r.item_id and em.method is not null),
  done as (
    select w.item_id, w.group_id, w.method, w.tick_at,
           case when w.std then 0 else coalesce(((select lg.legend -> w.method ->> 'minutes' from lg))::integer, 0) end as est
      from worked w where w.tick_at is not null),
  tot as (select coalesce(sum(est), 0) as s, count(*) as n from done)
  select d.item_id, d.group_id, d.method, d.est, d.tick_at,
         case when p_total is null then null
              when t.s > 0 then p_total * d.est::numeric / t.s
              else p_total / nullif(t.n, 0) end
    from done d, tot t;
$$;
revoke execute on function private.day_effort(uuid, numeric) from public, anon, authenticated;

create or replace function public.visit_day_report(p_job uuid)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  j public.jobs; v_day text; v_parts jsonb; v_skips jsonb; v_methods jsonb; v_totals jsonb; v_flags jsonb := '[]';
  v_first timestamptz; v_last timestamptz; v_in timestamptz; v_out timestamptz; v_start timestamptz; v_end timestamptz;
  v_start_basis text; v_end_basis text; v_total integer; v_quick integer; v_nophoto integer; v_over integer;
  v_by_method jsonb; v_run jsonb;
begin
  select * into j from public.jobs where id = p_job;
  if not found or not (private.can_work_job(p_job) or private.is_platform_admin()) then raise exception 'Job not found'; end if;
  v_day := private.job_weekday(p_job);

  select min(at), max(at) into v_first, v_last from private.day_activity(p_job);
  select min(e.at) into v_in from public.job_events e where e.job_id = p_job and e.kind = 'check_in';
  select max(e.at) into v_out from public.job_events e where e.job_id = p_job and e.kind = 'check_out';

  -- Start: the check-in, unless it was long before any work was recorded (checked in the evening before): then the first thing recorded.
  if v_in is not null and (v_first is null or v_in >= v_first - interval '3 hours') then v_start := v_in; v_start_basis := 'check_in';
  elsif v_first is not null then v_start := v_first; v_start_basis := 'first_activity'; end if;
  -- Finish: the check-out, or the last thing recorded while work is still open.
  if v_out is not null then v_end := v_out; v_end_basis := 'check_out';
  elsif v_last is not null then v_end := v_last; v_end_basis := 'last_activity'; end if;
  v_total := case when v_start is not null and v_end is not null and v_end >= v_start then round(extract(epoch from (v_end - v_start)) / 60)::integer end;

  with base as (select * from private.job_base_rows(p_job)),
  rows as (select * from private.job_planned_rows(p_job)),
  grp as (select group_id, min(group_name) as gname, min(section_name) as sname from (select group_id, group_name, section_name from base union all select group_id, group_name, section_name from rows) u group by group_id),
  ticks as (select r.group_id, count(*) filter (where d.at is not null) as done, count(*) as planned, min(d.at) as first_tick, max(d.at) as last_tick
              from rows r left join private.day_activity(p_job) d on d.what = 'tick' and d.item = r.item_id group by r.group_id),
  pics as (select a.grp as group_id, count(*) filter (where a.what = 'photo_before') as before_n, count(*) filter (where a.what = 'photo_after') as after_n,
                  min(a.at) as first_pic, max(a.at) as last_pic
             from private.day_activity(p_job) a where a.what in ('photo_before', 'photo_after') group by a.grp),
  skips as (select b.group_id, count(*) as skipped from public.visit_area_edits e join base b on b.item_id = e.item_id where e.job_id = p_job and e.kind = 'skip' group by b.group_id),
  eff as (select f.group_id, sum(f.est) as est, sum(f.mins) as mins from private.day_effort(p_job, v_total) f group by f.group_id),
  parts as (
    select g.group_id, g.gname, g.sname, coalesce(t.planned, 0) planned, coalesce(t.done, 0) done, coalesce(s.skipped, 0) skipped,
           coalesce(p.before_n, 0) before_n, coalesce(p.after_n, 0) after_n,
           least(t.first_tick, p.first_pic) first_at, greatest(t.last_tick, p.last_pic) last_at,
           e.est as est, e.mins as mins
      from grp g left join ticks t using (group_id) left join pics p using (group_id) left join skips s using (group_id) left join eff e using (group_id))
  select coalesce(jsonb_agg(jsonb_build_object(
           'group_id', group_id, 'section', sname, 'name', gname, 'tasks_planned', planned, 'tasks_done', done, 'tasks_skipped', skipped,
           'before_photos', before_n, 'after_photos', after_n, 'first_at', first_at, 'last_at', last_at,
           'est_minutes', est, 'assumed_minutes', case when mins is not null then round(mins)::integer end,
           'complete', (planned > 0 and done >= planned and after_n > 0),
           'needs_photo', (planned > 0 and done >= planned and after_n = 0))
         order by first_at nulls last, sname, gname), '[]')
    into v_parts from parts where planned > 0 or skipped > 0;

  -- Ergonomic balance: assumed time by method, and the longest run on one method in the order the areas were ticked.
  select coalesce(jsonb_agg(jsonb_build_object('method', method, 'assumed_minutes', round(m)::integer, 'share_pct', share) order by m desc, method), '[]')
    into v_by_method
    from (select method, m, case when sum(m) over () > 0 then round(100 * m / sum(m) over ())::integer end as share
            from (select f.method, sum(f.mins) as m from private.day_effort(p_job, v_total) f group by f.method) g) x;
  select jsonb_build_object('method', method, 'assumed_minutes', round(m)::integer, 'areas', n) into v_run
    from (select method, sum(mins) as m, count(*) as n
            from (select f.*, row_number() over (order by f.tick_at, f.item_id) - row_number() over (partition by f.method order by f.tick_at, f.item_id) as island
                    from private.day_effort(p_job, v_total) f) y
           group by method, island order by coalesce(sum(mins), 0) desc, count(*) desc limit 1) z;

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
  v_over := case when v_end is not null and j.scheduled_end is not null and v_end > j.scheduled_end then round(extract(epoch from (v_end - j.scheduled_end)) / 60)::integer else 0 end;

  if v_quick >= 8 then
    v_flags := v_flags || jsonb_build_array(jsonb_build_object('code', 'quick_ticks', 'text', v_quick || ' areas were ticked within a few seconds of the one before, so the order and times of those ticks are not a record of when each was done. Check that the photos show each one was done.'));
  end if;
  if v_nophoto > 0 then
    v_flags := v_flags || jsonb_build_array(jsonb_build_object('code', 'needs_photo', 'text', v_nophoto || ' task(s) are ticked but have no after photo, so they are not complete.'));
  end if;
  if v_over > 0 then
    v_flags := v_flags || jsonb_build_array(jsonb_build_object('code', 'overran', 'text', 'Work continued ' || v_over || ' minutes past the planned end.'));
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
    'planned_minutes', private.job_planned_minutes(p_job),
    'start_at', v_start, 'start_basis', v_start_basis, 'end_at', v_end, 'end_basis', v_end_basis, 'ended', (v_out is not null),
    'assumed_work_minutes', v_total, 'overran_minutes', v_over,
    'balance', jsonb_build_object('by_method', v_by_method, 'longest_run', v_run),
    'totals', v_totals, 'parts', v_parts, 'skipped', v_skips, 'method_changes', v_methods, 'flags', v_flags);
end;
$$;
