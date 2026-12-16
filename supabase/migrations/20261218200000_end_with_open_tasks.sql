-- The crew can end work with tasks still open. A task with ticked areas but no after photo is no longer a reason to keep the
-- visit open: it finishes, the task is not counted as evidenced (no photo, so the delivery measures leave it out), the day
-- report still flags it, and the check-out event names the parts that had no after photo. complete_job (the plain finish
-- used by visits not on a work schedule, and by rework visits) keeps its photo rule.
create function private.finish_visit(p_job uuid, p_lat numeric, p_lng numeric, p_allow_missing_photos boolean)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  v_job public.jobs;
  v_no_photo integer := 0;
  v_unticked integer;
  v_lat numeric; v_lng numeric; v_fence integer;
  v_missing text[] := '{}';
begin
  if not private.can_work_job(p_job) then raise exception 'You are not on this job'; end if;
  select * into v_job from public.jobs where id = p_job for update;
  if v_job.status <> 'in_progress' then raise exception 'Check in before completing the job'; end if;

  if private.job_uses_plan(p_job) then
    select coalesce(array_agg(g.group_id), '{}') into v_missing from (select distinct group_id from private.job_planned_rows(p_job)) g
     where not exists (select 1 from public.evidence e where e.job_id = p_job and e.area_id = g.group_id and e.kind = 'photo_after');
    v_no_photo := coalesce(array_length(v_missing, 1), 0);
    select count(*) into v_unticked from private.job_planned_rows(p_job) r
     where not exists (select 1 from public.plan_results pr where pr.job_id = p_job and pr.plan_item_id = r.item_id and pr.done);
    if v_no_photo > 0 and not (p_allow_missing_photos and v_job.rework_of_issue is null) then
      raise exception '% part(s) of the site still need an after photo', v_no_photo;
    end if;
    if v_unticked > 0 then raise exception '% cleaning area(s) still need ticking', v_unticked; end if;
  elsif private.job_has_schedule(p_job) then
    if not exists (select 1 from public.evidence e where e.job_id = p_job and e.kind = 'photo_after') then
      raise exception 'Take at least one after photo of the work';
    end if;
  else
    with areas as (
      select a ->> 'id' as area_id, coalesce(a -> 'standards', '[]'::jsonb) as standards
      from public.brief_versions bv, jsonb_array_elements(bv.schedule) sec, jsonb_array_elements(sec -> 'areas') a
      where bv.brief_id = v_job.brief_id and bv.version = v_job.brief_version
    )
    select
      (select count(*) from areas where not exists (
         select 1 from public.evidence e where e.job_id = p_job and e.area_id = areas.area_id and e.kind = 'photo_after')),
      (select count(*) from areas, jsonb_array_elements(areas.standards) st where not exists (
         select 1 from public.area_results r where r.job_id = p_job and r.area_id = areas.area_id
           and r.standard_id = st ->> 'id' and r.done_by_operative))
    into v_no_photo, v_unticked;
    if v_no_photo > 0 then raise exception '% area(s) still need an after photo', v_no_photo; end if;
    if v_unticked > 0 then raise exception '% standard(s) still need ticking', v_unticked; end if;
  end if;

  select s.lat, s.lng, s.geofence_m into v_lat, v_lng, v_fence from public.sites s where s.id = v_job.site_id;
  insert into public.job_events (job_id, kind, lat, lng, within_geofence, data)
  values (p_job, 'check_out', p_lat, p_lng,
          case when v_lat is null or p_lat is null then null
               else public.haversine_km(v_lat, v_lng, p_lat, p_lng) * 1000 <= v_fence end,
          case when coalesce(array_length(v_missing, 1), 0) > 0 and p_allow_missing_photos then jsonb_build_object('parts_without_after_photo', to_jsonb(v_missing)) else '{}'::jsonb end);
  update public.jobs set status = 'completed', updated_at = now() where id = p_job;
end;
$$;
revoke execute on function private.finish_visit(uuid, numeric, numeric, boolean) from public, anon, authenticated;

create or replace function public.complete_job(p_job uuid, p_lat numeric default null, p_lng numeric default null)
returns void language plpgsql security definer set search_path = ''
as $$
begin
  perform private.finish_visit(p_job, p_lat, p_lng, false);
end;
$$;

create or replace function public.end_work(p_job uuid, p_code text default null, p_reason text default null, p_lat numeric default null, p_lng numeric default null)
returns integer language plpgsql security definer set search_path = ''
as $$
declare
  v_code text := nullif(btrim(coalesce(p_code, '')), ''); v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_left text[]; v_total integer; r text;
begin
  if not private.can_work_job(p_job) then raise exception 'You are not on this job'; end if;
  if (select status from public.jobs where id = p_job) <> 'in_progress' then raise exception 'Start work before ending it'; end if;

  if private.job_uses_plan(p_job) then
    select count(*) into v_total from private.job_planned_rows(p_job);
    select coalesce(array_agg(x.item_id), '{}') into v_left from private.job_planned_rows(p_job) x
     where not exists (select 1 from public.plan_results pr where pr.job_id = p_job and pr.plan_item_id = x.item_id and pr.done);
    if coalesce(array_length(v_left, 1), 0) > 0 then
      if v_code is null then raise exception 'Say why the unfinished areas are being left'; end if;
      if v_code not in ('next_visit', 'not_accessible', 'equipment_fault', 'not_needed', 'out_of_time', 'safety', 'supplies', 'other') then raise exception 'Unknown reason'; end if;
      if v_code = 'other' and v_reason is null then raise exception 'Say why the unfinished areas are being left'; end if;
      foreach r in array v_left loop
        if exists (select 1 from public.visit_area_edits e where e.job_id = p_job and e.item_id = r and e.kind = 'add') then
          delete from public.visit_area_edits where job_id = p_job and item_id = r;
          delete from public.plan_results where job_id = p_job and plan_item_id = r;
        else
          insert into public.visit_area_edits (job_id, kind, item_id, reason, reason_code, created_by)
            values (p_job, 'skip', r, left(coalesce(v_reason, private.skip_reason_label(v_code)), 300), v_code, (select auth.uid()))
            on conflict (job_id, item_id) do update set kind = 'skip', name = null, method = null, reason = excluded.reason, reason_code = excluded.reason_code, created_by = excluded.created_by;
        end if;
      end loop;
    end if;
  end if;

  -- Ending work never waits for an after photo (a rework visit still does): a part without one finishes as not evidenced.
  perform private.finish_visit(p_job, p_lat, p_lng, true);
  return coalesce(array_length(v_left, 1), 0);
end;
$$;
