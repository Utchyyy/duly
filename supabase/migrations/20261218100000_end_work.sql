-- "End work": the crew close the work sheet in one step. Whatever is still unticked is recorded as skipped with one reason
-- (usually "do it on the next visit"), then the visit is finished with the usual checks: every part that was worked still
-- needs its after photo. Nothing ticked at all cannot be ended this way. A visit that is not on a work schedule finishes as before.
create function public.end_work(p_job uuid, p_code text default null, p_reason text default null, p_lat numeric default null, p_lng numeric default null)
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
      if array_length(v_left, 1) = v_total then raise exception 'Nothing has been ticked yet. Tick what was done before ending work'; end if;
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

  -- The usual finish: refuses (and so undoes the skips above) when a part that was worked has no after photo.
  perform public.complete_job(p_job, p_lat, p_lng);
  return coalesce(array_length(v_left, 1), 0);
end;
$$;
revoke execute on function public.end_work(uuid, text, text, numeric, numeric) from public, anon;
grant execute on function public.end_work(uuid, text, text, numeric, numeric) to authenticated;
