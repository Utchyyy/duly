-- The crew on site can change the day's checklist for one visit: skip a planned cleaning area (with a reason), reword one,
-- or add one the schedule did not plan. The locked work schedule is never touched; the edits belong to the visit only.
-- Everything that reads `private.job_planned_rows` (ticking, photos, completing, judging, audits, measures) follows.

create table public.visit_area_edits (
  id uuid primary key default gen_random_uuid(),
  job_id uuid not null references public.jobs(id) on delete cascade,
  kind text not null check (kind in ('skip', 'rename', 'add')),
  item_id text not null check (length(item_id) between 1 and 60),
  group_id text check (group_id is null or length(group_id) between 1 and 60),
  name text check (name is null or length(btrim(name)) between 1 and 120),
  reason text check (reason is null or length(reason) <= 300),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (job_id, item_id),
  check ((kind = 'skip' and reason is not null and length(btrim(reason)) > 0)
      or (kind = 'rename' and name is not null)
      or (kind = 'add' and name is not null and group_id is not null))
);
create index visit_area_edits_created_by_idx on public.visit_area_edits (created_by);
alter table public.visit_area_edits enable row level security;
create policy "visit area edits visible" on public.visit_area_edits for select to authenticated using (private.can_see_job(job_id));
create trigger audit_visit_area_edits after insert or update or delete on public.visit_area_edits for each row execute function private.audit_row();

-- The schedule's own rows for the visit's weekday (what job_planned_rows was before edits).
create function private.job_base_rows(p_job uuid)
returns table (item_id text, item_name text, group_id text, group_name text, section_name text)
language sql stable security definer set search_path = ''
as $$
  select a ->> 'id', a ->> 'name', ss ->> 'id', ss ->> 'name', s ->> 'name'
    from jsonb_array_elements(coalesce(private.job_workplan(p_job) -> 'sections', '[]')) s,
         jsonb_array_elements(coalesce(s -> 'subsections', '[]')) ss,
         jsonb_array_elements(coalesce(ss -> 'areas', '[]')) a
   where jsonb_exists(coalesce(a -> 'days', '{}'), private.job_weekday(p_job))
     and (private.rework_item(p_job) is null or a ->> 'id' = private.rework_item(p_job));
$$;

create or replace function private.job_planned_rows(p_job uuid)
returns table (item_id text, item_name text, group_id text, group_name text, section_name text)
language sql stable security definer set search_path = ''
as $$
  select b.item_id, coalesce(e.name, b.item_name), b.group_id, b.group_name, b.section_name
    from private.job_base_rows(p_job) b
    left join public.visit_area_edits e on e.job_id = p_job and e.item_id = b.item_id
   where coalesce(e.kind, '') <> 'skip'
  union all
  select e.item_id, e.name, e.group_id, b.group_name, b.section_name
    from public.visit_area_edits e
    join (select distinct on (group_id) group_id, group_name, section_name from private.job_base_rows(p_job)) b on b.group_id = e.group_id
   where e.job_id = p_job and e.kind = 'add';
$$;

-- Whether the schedule decides the check is about the schedule, not the day's edits.
create or replace function private.job_uses_plan(p_job uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from private.job_base_rows(p_job));
$$;

revoke execute on function private.job_base_rows(uuid) from public, anon, authenticated;

create function private.can_edit_visit_checklist(p_job uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.jobs j where j.id = p_job and j.status = 'in_progress' and j.rework_of_issue is null)
     and private.job_uses_plan(p_job)
     and private.can_work_job(p_job);
$$;
revoke execute on function private.can_edit_visit_checklist(uuid) from public, anon, authenticated;

-- Skip, reword or add one cleaning area on this visit. 'undo' puts a skipped or reworded area back, or removes an added one.
create function public.edit_visit_area(p_job uuid, p_kind text, p_item text default null, p_name text default null, p_reason text default null, p_group text default null)
returns void language plpgsql security definer set search_path = ''
as $$
declare v_name text := nullif(btrim(coalesce(p_name, '')), ''); v_reason text := nullif(btrim(coalesce(p_reason, '')), ''); v_item text := p_item;
begin
  if not private.can_see_job(p_job) then raise exception 'Job not found'; end if;
  if not private.can_edit_visit_checklist(p_job) then
    raise exception 'The checklist can be changed by the crew while the visit is in progress';
  end if;
  if p_kind not in ('skip', 'rename', 'add', 'undo') then raise exception 'Unknown change'; end if;

  if p_kind = 'add' then
    if v_name is null then raise exception 'Say what to add'; end if;
    if not exists (select 1 from private.job_base_rows(p_job) r where r.group_id = p_group) then raise exception 'Choose a part of the site from today''s list'; end if;
    insert into public.visit_area_edits (job_id, kind, item_id, group_id, name, reason, created_by)
      values (p_job, 'add', 'x' || replace(gen_random_uuid()::text, '-', ''), p_group, left(v_name, 120), left(v_reason, 300), (select auth.uid()));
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

  -- skip or rename: the area must be one of today's (scheduled or added)
  if not exists (select 1 from private.job_base_rows(p_job) r where r.item_id = v_item)
     and not exists (select 1 from public.visit_area_edits e where e.job_id = p_job and e.item_id = v_item and e.kind = 'add') then
    raise exception 'That area is not on this visit''s checklist';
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

  -- skip
  if v_reason is null then raise exception 'Say why this area is being skipped'; end if;
  if exists (select 1 from public.visit_area_edits e where e.job_id = p_job and e.item_id = v_item and e.kind = 'add') then
    raise exception 'Remove an added area instead of skipping it';
  end if;
  if exists (select 1 from public.plan_results pr where pr.job_id = p_job and pr.plan_item_id = v_item and pr.done) then
    raise exception 'Untick this area before skipping it';
  end if;
  if (select count(*) from private.job_planned_rows(p_job)) <= 1 then
    raise exception 'At least one area must stay on the checklist';
  end if;
  insert into public.visit_area_edits (job_id, kind, item_id, reason, created_by) values (p_job, 'skip', v_item, left(v_reason, 300), (select auth.uid()))
    on conflict (job_id, item_id) do update set kind = 'skip', name = null, reason = excluded.reason, created_by = excluded.created_by;
end;
$$;
revoke execute on function public.edit_visit_area(uuid, text, text, text, text, text) from public, anon;
grant execute on function public.edit_visit_area(uuid, text, text, text, text, text) to authenticated;


-- A complaint may name an area the crew added on the day: its label comes from the visit's own edit.
create or replace function private.issue_plan_item()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare v_plan jsonb; v_label text;
begin
  if new.plan_item_id is null then new.plan_label := null; return new; end if;
  if tg_op = 'UPDATE' and new.plan_item_id is not distinct from old.plan_item_id then new.plan_label := old.plan_label; return new; end if;
  select ws.plan into v_plan from public.jobs j join public.work_schedules ws on ws.quote_id = j.quote_id and ws.status = 'locked' where j.id = new.job_id;
  if v_plan is null then raise exception 'This job has no work schedule to point at'; end if;
  v_label := private.plan_item_label(v_plan, new.plan_item_id);
  if v_label is null then
    select concat_ws(' > ', b.section_name, b.group_name, e.name) into v_label
      from public.visit_area_edits e
      join (select distinct on (group_id) group_id, group_name, section_name from private.job_base_rows(new.job_id)) b on b.group_id = e.group_id
     where e.job_id = new.job_id and e.item_id = new.plan_item_id and e.kind = 'add';
  end if;
  if v_label is null then raise exception 'That cleaning area is not in the work schedule'; end if;
  new.plan_label := v_label;
  return new;
end;
$$;

create or replace function public.book_rework(p_issue uuid, p_start timestamptz)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  i public.issues; j public.jobs; v_minutes integer; v_job uuid; v_when text;
begin
  select * into i from public.issues where id = p_issue for update;
  if not found or i.job_id is null then raise exception 'Issue not found'; end if;
  select * into j from public.jobs where id = i.job_id;
  if not (private.is_platform_admin() or (private.is_vendor_staff(j.vendor_org_id) and i.kind <> 'safeguarding')) then
    raise exception 'Issue not found';
  end if;
  if i.kind in ('safeguarding', 'damage', 'conduct') then
    raise exception 'A rework visit is for quality, access and no-show problems. Duly handles this kind of report directly.';
  end if;
  if i.status not in ('open', 'vendor_fix') then raise exception 'This problem is already %', replace(i.status::text, '_', ' '); end if;
  if j.rework_of_issue is not null then raise exception 'This was already a rework visit: Duly will step in'; end if;
  if i.plan_item_id is null then raise exception 'A rework visit needs the complaint to name a cleaning area'; end if;
  if left(i.plan_item_id, 1) = 'x' and not exists (select 1 from private.job_base_rows(i.job_id) r where r.item_id = i.plan_item_id) then
    raise exception 'An area added on the day cannot be redone as a rework visit: Duly will step in';
  end if;
  if exists (select 1 from public.jobs r where r.rework_of_issue = p_issue and r.status not in ('cancelled', 'disputed')) then
    raise exception 'A rework visit is already booked for this problem';
  end if;
  if p_start is null or p_start < now() then raise exception 'Choose a start time in the future'; end if;

  -- The visit is as long as the vendor's own minutes for that area (at least 30).
  select coalesce(max(((ws.legend -> dv.value) ->> 'minutes')::integer), 0) into v_minutes
    from public.work_schedules ws,
         jsonb_array_elements(coalesce(ws.plan -> 'sections', '[]')) s,
         jsonb_array_elements(coalesce(s -> 'subsections', '[]')) ss,
         jsonb_array_elements(coalesce(ss -> 'areas', '[]')) a,
         jsonb_each_text(coalesce(a -> 'days', '{}')) dv
   where ws.quote_id = j.quote_id and ws.status = 'locked' and a ->> 'id' = i.plan_item_id;
  if not exists (select 1 from public.work_schedules ws, jsonb_array_elements(coalesce(ws.plan -> 'sections', '[]')) s,
                        jsonb_array_elements(coalesce(s -> 'subsections', '[]')) ss, jsonb_array_elements(coalesce(ss -> 'areas', '[]')) a
                  where ws.quote_id = j.quote_id and ws.status = 'locked' and a ->> 'id' = i.plan_item_id) then
    raise exception 'That cleaning area is not in the locked work schedule';
  end if;
  v_minutes := greatest(30, v_minutes);

  insert into public.jobs (buyer_org_id, vendor_org_id, site_id, brief_id, brief_version, contract_id, quote_id,
                           status, scheduled_start, scheduled_end, value, currency, rework_of_issue)
  values (j.buyer_org_id, j.vendor_org_id, j.site_id, j.brief_id, j.brief_version, null, j.quote_id,
          'matched', p_start, p_start + make_interval(mins => v_minutes), null, j.currency, p_issue)
  returning id into v_job;
  insert into public.job_events (job_id, kind, data)
  values (v_job, 'status_change', jsonb_build_object('to', 'matched', 'rework_of_issue', p_issue, 'area', i.plan_label, 'item', i.plan_item_id));
  if i.status = 'open' then update public.issues set status = 'vendor_fix' where id = p_issue; end if;

  begin
    v_when := private.local_when(p_start, j.buyer_org_id);
    perform private.notify(i.raised_by, null, 'issues', 'rework_booked', 'A visit is booked to put it right',
      format('The cleaner will come back on %s to put right: %s.', v_when, coalesce(i.plan_label, 'the area you reported')),
      '/jobs/' || v_job, 'rework-booked:' || v_job);
  exception when others then
    raise warning 'notification (rework booked) failed: %', sqlerrm;
  end;
  return v_job;
end;
$$;
