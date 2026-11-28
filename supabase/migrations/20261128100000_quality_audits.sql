-- Vendor quality audits: a supervisor inspects a finished visit and marks each planned cleaning area pass or fail.
-- The score is worked out here, never in the app. The vendor sees everything; an Enterprise sees the score and the areas that failed
-- (no auditor, no free-text notes); no pay or price appears anywhere.

create table public.quality_audits (
  id uuid primary key default gen_random_uuid(),
  job_id uuid not null unique references public.jobs(id) on delete cascade,
  vendor_org_id uuid not null references public.organisations(id) on delete cascade,
  auditor uuid references auth.users(id) on delete set null,
  audited_at timestamptz not null default now(),
  score numeric(5,1) check (score between 0 and 100),
  note text check (note is null or length(note) <= 2000),
  created_at timestamptz not null default now()
);
create index quality_audits_vendor_idx on public.quality_audits (vendor_org_id, audited_at);
create index quality_audits_auditor_idx on public.quality_audits (auditor);

create table public.quality_audit_items (
  audit_id uuid not null references public.quality_audits(id) on delete cascade,
  item_id text not null check (length(item_id) between 1 and 60),
  item_name text not null check (length(item_name) between 1 and 200),
  result text not null check (result in ('pass', 'fail', 'na')),
  note text check (note is null or length(note) <= 1000),
  primary key (audit_id, item_id)
);

alter table public.quality_audits enable row level security;
alter table public.quality_audit_items enable row level security;

-- Reads only; every write goes through record_quality_audit.
create policy "audits read by vendor staff and Duly" on public.quality_audits for select to authenticated
  using (private.is_vendor_staff(vendor_org_id) or private.is_platform_admin());
create policy "audit items read by vendor staff and Duly" on public.quality_audit_items for select to authenticated
  using (exists (select 1 from public.quality_audits a where a.id = audit_id and (private.is_vendor_staff(a.vendor_org_id) or private.is_platform_admin())));

create trigger audit_quality_audits after insert or update or delete on public.quality_audits for each row execute function private.audit_row();

-- Record (or redo) the audit of a visit. p_items is [{item_id, result, note}]. Vendor admin or dispatcher staff of the visit's vendor, or Duly.
create function public.record_quality_audit(p_job uuid, p_items jsonb, p_note text default null)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  j public.jobs; v_audit uuid; v_pass integer; v_fail integer; v_item jsonb; v_name text; v_planned integer; v_result text;
begin
  select * into j from public.jobs where id = p_job;
  if not found then raise exception 'Visit not found'; end if;
  if not (private.is_vendor_staff(j.vendor_org_id) or private.is_platform_admin()) then raise exception 'Not allowed to audit this visit'; end if;
  if j.status in ('requested', 'matched', 'en_route', 'on_site', 'in_progress', 'cancelled') then raise exception 'Audit a visit once it is finished'; end if;
  if j.rework_of_issue is not null then raise exception 'A rework visit is not audited'; end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'Mark at least one area'; end if;

  select count(*) into v_planned from private.job_planned_rows(p_job);

  insert into public.quality_audits (job_id, vendor_org_id, auditor, audited_at, score, note)
  values (p_job, j.vendor_org_id, auth.uid(), now(), null, nullif(trim(p_note), ''))
  on conflict (job_id) do update set auditor = excluded.auditor, audited_at = excluded.audited_at, note = excluded.note
  returning id into v_audit;
  delete from public.quality_audit_items where audit_id = v_audit;

  for v_item in select * from jsonb_array_elements(p_items) loop
    v_result := v_item ->> 'result';
    if v_result is null or v_result not in ('pass', 'fail', 'na') then raise exception 'Each area needs a result of pass, fail or na'; end if;
    if v_planned > 0 then
      select r.item_name into v_name from private.job_planned_rows(p_job) r where r.item_id = v_item ->> 'item_id';
      if v_name is null then raise exception 'That area is not planned for this visit'; end if;
    elsif v_item ->> 'item_id' = 'visit' then
      v_name := 'The visit as a whole';
    else
      raise exception 'That area is not planned for this visit';
    end if;
    insert into public.quality_audit_items (audit_id, item_id, item_name, result, note)
    values (v_audit, v_item ->> 'item_id', v_name, v_result, nullif(trim(v_item ->> 'note'), ''));
  end loop;

  select count(*) filter (where result = 'pass'), count(*) filter (where result = 'fail') into v_pass, v_fail
    from public.quality_audit_items where audit_id = v_audit;
  update public.quality_audits set score = case when v_pass + v_fail = 0 then null else round(100.0 * v_pass / (v_pass + v_fail), 1) end where id = v_audit;
  return v_audit;
end;
$$;

-- A vendor's audits in a date range (by visit start): its own view, with the notes.
create function public.vendor_quality_audits(p_vendor uuid, p_from date, p_to date)
returns table (audit_id uuid, job_id uuid, site_name text, scheduled_start timestamptz, audited_at timestamptz, score numeric, passed integer, failed integer, note text)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not (private.is_vendor_staff(p_vendor) or private.is_platform_admin()) then raise exception 'Not allowed to see these audits'; end if;
  return query
  select a.id, j.id, s.name, j.scheduled_start, a.audited_at, a.score,
         (select count(*)::integer from public.quality_audit_items i where i.audit_id = a.id and i.result = 'pass'),
         (select count(*)::integer from public.quality_audit_items i where i.audit_id = a.id and i.result = 'fail'),
         a.note
    from public.quality_audits a join public.jobs j on j.id = a.job_id join public.sites s on s.id = j.site_id
   where a.vendor_org_id = p_vendor and j.scheduled_start >= p_from and j.scheduled_start < p_to + 1
   order by j.scheduled_start desc, a.id;
end;
$$;

-- An Enterprise's view of its vendors' audits: score and failed areas only (no auditor, no notes).
create function public.enterprise_quality_audits(p_enterprise uuid, p_from date, p_to date)
returns table (audit_id uuid, job_id uuid, vendor_org_id uuid, vendor_name text, site_name text, scheduled_start timestamptz, audited_at timestamptz, score numeric, failed_areas text[])
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not (private.is_platform_admin() or private.is_member(p_enterprise)) then raise exception 'Not allowed to see this Enterprise''s audits'; end if;
  if not private.is_enterprise(p_enterprise) then raise exception 'That is not an Enterprise'; end if;
  return query
  select a.id, j.id, j.vendor_org_id, vo.name, s.name, j.scheduled_start, a.audited_at, a.score,
         coalesce((select array_agg(i.item_name order by i.item_name) from public.quality_audit_items i where i.audit_id = a.id and i.result = 'fail'), '{}')
    from public.quality_audits a
    join public.jobs j on j.id = a.job_id
    join public.sites s on s.id = j.site_id
    join public.organisations vo on vo.id = j.vendor_org_id
   where j.buyer_org_id = p_enterprise and j.scheduled_start >= p_from and j.scheduled_start < p_to + 1
   order by a.score nulls last, j.scheduled_start desc, a.id;
end;
$$;


-- The areas an audit of this visit covers, with any earlier marks, for the audit form. Vendor staff of the visit's vendor, or Duly.
create function public.quality_audit_areas(p_job uuid)
returns table (item_id text, item_name text, group_name text, section_name text, result text, note text)
language plpgsql stable security definer set search_path = ''
as $$
declare j public.jobs; v_planned integer;
begin
  select * into j from public.jobs where id = p_job;
  if not found or not (private.is_vendor_staff(j.vendor_org_id) or private.is_platform_admin()) then raise exception 'Not allowed to audit this visit'; end if;
  select count(*) into v_planned from private.job_planned_rows(p_job);
  if v_planned = 0 then
    return query select 'visit'::text, 'The visit as a whole'::text, null::text, null::text, i.result, i.note
      from (select 1) x left join public.quality_audits a on a.job_id = p_job left join public.quality_audit_items i on i.audit_id = a.id and i.item_id = 'visit';
    return;
  end if;
  return query
  select r.item_id, r.item_name, r.group_name, r.section_name, i.result, i.note
    from private.job_planned_rows(p_job) r
    left join public.quality_audits a on a.job_id = p_job
    left join public.quality_audit_items i on i.audit_id = a.id and i.item_id = r.item_id
   order by r.section_name, r.group_name, r.item_name, r.item_id;
end;
$$;

revoke all on function public.quality_audit_areas(uuid), public.record_quality_audit(uuid, jsonb, text), public.vendor_quality_audits(uuid, date, date), public.enterprise_quality_audits(uuid, date, date) from public, anon;
grant execute on function public.quality_audit_areas(uuid), public.record_quality_audit(uuid, jsonb, text), public.vendor_quality_audits(uuid, date, date), public.enterprise_quality_audits(uuid, date, date) to authenticated;
