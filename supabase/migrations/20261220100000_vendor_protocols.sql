-- Cleaning protocols: a vendor's own written method for a surface and a contamination (what to use, how much, how long,
-- what to wear). Vendor admin or dispatcher staff write them; only a vendor administrator approves one; the crew see only
-- approved protocols, on the visit's sheet, for the cleaning areas the protocol is linked to by name. Nothing here is
-- written by AI and nothing ranks or prices. The Enterprise and Client never see protocols.

create table public.vendor_protocols (
  id uuid primary key default gen_random_uuid(),
  vendor_org_id uuid not null references public.organisations(id) on delete cascade,
  title text not null check (length(trim(title)) between 1 and 120),
  surface text check (surface is null or length(surface) <= 120),
  contamination text check (contamination is null or length(contamination) <= 120),
  method text check (method is null or method in ('scrub', 'wash', 'clean', 'mop', 'hoover')),
  steps text not null check (length(trim(steps)) between 1 and 4000),
  dilution text check (dilution is null or length(dilution) <= 300),
  contact_minutes integer check (contact_minutes is null or contact_minutes between 0 and 600),
  ppe text check (ppe is null or length(ppe) <= 500),
  precautions text check (precautions is null or length(precautions) <= 1500),
  status text not null default 'draft' check (status in ('draft', 'pending', 'approved', 'rejected')),
  review_note text check (review_note is null or length(review_note) <= 500),
  submitted_at timestamptz,
  reviewed_by uuid references auth.users(id) on delete set null,
  reviewed_at timestamptz,
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index vendor_protocols_vendor_idx on public.vendor_protocols (vendor_org_id, status);
create index vendor_protocols_reviewed_by_idx on public.vendor_protocols (reviewed_by);
create index vendor_protocols_created_by_idx on public.vendor_protocols (created_by);

create table public.protocol_links (
  protocol_id uuid not null references public.vendor_protocols(id) on delete cascade,
  vendor_org_id uuid not null references public.organisations(id) on delete cascade,
  area_name text not null check (length(trim(area_name)) between 1 and 200),
  primary key (protocol_id, area_name)
);
create index protocol_links_vendor_idx on public.protocol_links (vendor_org_id, lower(area_name));

alter table public.vendor_protocols enable row level security;
alter table public.protocol_links enable row level security;

-- Reads only; every write goes through the functions below.
create policy "protocols read by vendor staff and Duly" on public.vendor_protocols for select to authenticated
  using (private.is_vendor_staff(vendor_org_id) or private.is_platform_admin());
create policy "protocol links read by vendor staff and Duly" on public.protocol_links for select to authenticated
  using (private.is_vendor_staff(vendor_org_id) or private.is_platform_admin());

create trigger audit_vendor_protocols_insert after insert on public.vendor_protocols for each row execute function private.audit_row();
create trigger audit_vendor_protocols_status after update on public.vendor_protocols
  for each row when (old.status is distinct from new.status) execute function private.audit_row();
create trigger audit_vendor_protocols_delete after delete on public.vendor_protocols for each row execute function private.audit_row();

-- Create (p_id null) or change a protocol. Any change to what it says takes it back to draft, so an approval always covers
-- the words as they now stand.
create function public.save_protocol(p_vendor uuid, p_id uuid, p_data jsonb)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid; v_old public.vendor_protocols; v_new public.vendor_protocols;
begin
  if not (private.is_vendor_staff(p_vendor) or private.is_platform_admin()) then raise exception 'Not allowed'; end if;
  if jsonb_typeof(p_data) <> 'object' then raise exception 'Protocol is not in the right shape'; end if;
  if p_id is null then
    insert into public.vendor_protocols (vendor_org_id, title, surface, contamination, method, steps, dilution, contact_minutes, ppe, precautions)
    values (p_vendor, p_data ->> 'title', nullif(trim(p_data ->> 'surface'), ''), nullif(trim(p_data ->> 'contamination'), ''),
            nullif(p_data ->> 'method', ''), p_data ->> 'steps', nullif(trim(p_data ->> 'dilution'), ''),
            nullif(p_data ->> 'contact_minutes', '')::integer, nullif(trim(p_data ->> 'ppe'), ''), nullif(trim(p_data ->> 'precautions'), ''))
    returning id into v_id;
    return v_id;
  end if;
  select * into v_old from public.vendor_protocols where id = p_id and vendor_org_id = p_vendor for update;
  if not found then raise exception 'Protocol not found'; end if;
  update public.vendor_protocols set
    title = p_data ->> 'title', surface = nullif(trim(p_data ->> 'surface'), ''), contamination = nullif(trim(p_data ->> 'contamination'), ''),
    method = nullif(p_data ->> 'method', ''), steps = p_data ->> 'steps', dilution = nullif(trim(p_data ->> 'dilution'), ''),
    contact_minutes = nullif(p_data ->> 'contact_minutes', '')::integer, ppe = nullif(trim(p_data ->> 'ppe'), ''),
    precautions = nullif(trim(p_data ->> 'precautions'), ''), updated_at = now()
   where id = p_id returning * into v_new;
  if (v_old.title, v_old.surface, v_old.contamination, v_old.method, v_old.steps, v_old.dilution, v_old.contact_minutes, v_old.ppe, v_old.precautions)
     is distinct from
     (v_new.title, v_new.surface, v_new.contamination, v_new.method, v_new.steps, v_new.dilution, v_new.contact_minutes, v_new.ppe, v_new.precautions)
     and v_old.status <> 'draft' then
    update public.vendor_protocols set status = 'draft', submitted_at = null, reviewed_by = null, reviewed_at = null, review_note = null where id = p_id;
  end if;
  return p_id;
end;
$$;

create function public.delete_protocol(p_id uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare v_vendor uuid;
begin
  select vendor_org_id into v_vendor from public.vendor_protocols where id = p_id;
  if v_vendor is null then raise exception 'Protocol not found'; end if;
  if not (private.is_vendor_staff(v_vendor) or private.is_platform_admin()) then raise exception 'Not allowed'; end if;
  delete from public.vendor_protocols where id = p_id;
end;
$$;

-- Staff ask for approval.
create function public.submit_protocol(p_id uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare v public.vendor_protocols;
begin
  select * into v from public.vendor_protocols where id = p_id for update;
  if not found then raise exception 'Protocol not found'; end if;
  if not (private.is_vendor_staff(v.vendor_org_id) or private.is_platform_admin()) then raise exception 'Not allowed'; end if;
  if v.status not in ('draft', 'rejected') then raise exception 'Only a draft or rejected protocol can be sent for approval'; end if;
  update public.vendor_protocols set status = 'pending', submitted_at = now(), review_note = null, reviewed_by = null, reviewed_at = null where id = p_id;
end;
$$;

-- Only a vendor administrator (or Duly) decides. A rejection needs a reason.
create function public.review_protocol(p_id uuid, p_approve boolean, p_note text default null)
returns void language plpgsql security definer set search_path = ''
as $$
declare v public.vendor_protocols;
begin
  select * into v from public.vendor_protocols where id = p_id for update;
  if not found then raise exception 'Protocol not found'; end if;
  if not (private.has_org_role(v.vendor_org_id, array['vendor_admin']::public.member_role[]) or private.is_platform_admin()) then
    raise exception 'Only the vendor administrator can approve a protocol';
  end if;
  if v.status <> 'pending' then raise exception 'Only a protocol waiting for approval can be decided'; end if;
  if not p_approve and coalesce(length(trim(p_note)), 0) = 0 then raise exception 'Say why it is rejected'; end if;
  update public.vendor_protocols set status = case when p_approve then 'approved' else 'rejected' end,
    review_note = nullif(trim(p_note), ''), reviewed_by = auth.uid(), reviewed_at = now() where id = p_id;
end;
$$;

-- Replace the cleaning-area names a protocol applies to (an area's own name or its sub-section's, any case).
create function public.set_protocol_links(p_id uuid, p_names text[])
returns void language plpgsql security definer set search_path = ''
as $$
declare v_vendor uuid; n text;
begin
  select vendor_org_id into v_vendor from public.vendor_protocols where id = p_id;
  if v_vendor is null then raise exception 'Protocol not found'; end if;
  if not (private.is_vendor_staff(v_vendor) or private.is_platform_admin()) then raise exception 'Not allowed'; end if;
  if coalesce(array_length(p_names, 1), 0) > 100 then raise exception 'Too many areas'; end if;
  delete from public.protocol_links where protocol_id = p_id;
  foreach n in array coalesce(p_names, '{}') loop
    if length(trim(n)) between 1 and 200 then
      insert into public.protocol_links (protocol_id, vendor_org_id, area_name) values (p_id, v_vendor, trim(n)) on conflict do nothing;
    end if;
  end loop;
end;
$$;

-- For the crew sheet: the approved protocols for the areas planned on this visit. Crew on the visit, vendor staff and Duly;
-- never the buyer side.
create function public.job_protocols(p_job uuid)
returns table (item_id text, protocol_id uuid, title text, surface text, contamination text, method text, steps text,
               dilution text, contact_minutes integer, ppe text, precautions text)
language plpgsql stable security definer set search_path = ''
as $$
declare v_vendor uuid;
begin
  select vendor_org_id into v_vendor from public.jobs where id = p_job;
  if v_vendor is null then raise exception 'Visit not found'; end if;
  if not (private.can_work_job(p_job) or private.is_vendor_staff(v_vendor) or private.is_platform_admin()) then raise exception 'Not allowed'; end if;
  return query
    select r.item_id, p.id, p.title, p.surface, p.contamination, p.method, p.steps, p.dilution, p.contact_minutes, p.ppe, p.precautions
      from private.job_planned_rows(p_job) r
      join public.protocol_links l on l.vendor_org_id = v_vendor
           and lower(l.area_name) in (lower(trim(r.item_name)), lower(trim(r.group_name)))
      join public.vendor_protocols p on p.id = l.protocol_id and p.status = 'approved'
     order by r.item_id, p.title;
end;
$$;

revoke execute on function public.save_protocol(uuid, uuid, jsonb), public.delete_protocol(uuid), public.submit_protocol(uuid),
  public.review_protocol(uuid, boolean, text), public.set_protocol_links(uuid, text[]), public.job_protocols(uuid) from public, anon;
grant execute on function public.save_protocol(uuid, uuid, jsonb), public.delete_protocol(uuid), public.submit_protocol(uuid),
  public.review_protocol(uuid, boolean, text), public.set_protocol_links(uuid, text[]), public.job_protocols(uuid) to authenticated;
