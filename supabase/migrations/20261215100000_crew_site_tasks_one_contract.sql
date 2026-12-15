-- 1. A cleaner who is on site (checked in to a visit at that site for that vendor) can raise a focus task for it, for an issue that comes up
--    while they are there. It is a task of the vendor's side; the Enterprise and Duly see it like any other. Raising the same words twice
--    (a double tap, a second attempt on a bad signal) returns the task already open instead of making another.
-- 2. A vendor cannot have two active contracts at one site that are worked on the same weekdays: accepting a second quote for the same work
--    used to double every visit (two cleaners' lists showed each day twice).
create function private.crew_on_site(p_site uuid, p_vendor uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.jobs j join public.job_assignments a on a.job_id = j.id
                  where j.site_id = p_site and j.vendor_org_id = p_vendor and j.status = 'in_progress' and a.user_id = (select auth.uid()));
$$;
revoke execute on function private.crew_on_site(uuid, uuid) from public, anon;
grant execute on function private.crew_on_site(uuid, uuid) to authenticated;

create or replace function public.raise_focus_task(p_site uuid, p_vendor uuid, p_body text, p_area text default null, p_urgency text default 'normal', p_due timestamptz default null)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare v_side text; v_id uuid; v_tz text; v_due timestamptz;
begin
  if not exists (select 1 from public.sites where id = p_site) then raise exception 'Site not found'; end if;
  if private.is_platform_admin() then v_side := 'duly';
  elsif private.is_vendor_staff(p_vendor) then v_side := 'vendor';
  elsif private.crew_on_site(p_site, p_vendor) then v_side := 'vendor';
  elsif private.is_site_buyer_manager(p_site) then v_side := 'enterprise';
  else raise exception 'Not allowed to raise a task here'; end if;
  if not exists (select 1 from public.jobs j where j.site_id = p_site and j.vendor_org_id = p_vendor and j.status <> 'cancelled') then
    raise exception 'That vendor does not clean this site';
  end if;
  if p_body is null or length(trim(p_body)) = 0 then raise exception 'Say what needs doing'; end if;
  -- the same person saying the same thing about the same site while it is still open is one task
  select t.id into v_id from public.focus_tasks t
   where t.site_id = p_site and t.vendor_org_id = p_vendor and t.status = 'open' and t.raised_by is not distinct from auth.uid()
     and lower(t.body) = lower(trim(p_body)) and coalesce(lower(t.area_name), '') = coalesce(lower(nullif(trim(p_area), '')), '')
   order by t.created_at desc limit 1;
  if v_id is not null then return v_id; end if;
  -- "today" means the end of today in the site's market timezone (the rule the overdue alerts rely on)
  v_due := p_due;
  if v_due is null and p_urgency = 'today' then
    select coalesce(m.timezone, 'UTC') into v_tz from public.sites s join public.organisations o on o.id = s.org_id left join public.markets m on m.code = o.market where s.id = p_site;
    v_tz := coalesce(v_tz, 'UTC');
    v_due := (date_trunc('day', now() at time zone v_tz) + interval '1 day') at time zone v_tz;
  end if;
  insert into public.focus_tasks (site_id, vendor_org_id, body, area_name, urgency, due_by, raised_by, raised_by_side)
  values (p_site, p_vendor, trim(p_body), nullif(trim(p_area), ''), p_urgency, v_due, auth.uid(), v_side)
  returning id into v_id;
  return v_id;
end;
$$;

create function private.contract_days(p_brief uuid, p_version integer)
returns text[] language sql stable security definer set search_path = ''
as $$
  select coalesce((select nullif(bv.preferred_days, '{}') from public.brief_versions bv where bv.brief_id = p_brief and bv.version = p_version),
                  array['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun']);
$$;
revoke execute on function private.contract_days(uuid, integer) from public, anon, authenticated;

create function private.one_active_contract_per_site()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  if new.status = 'active' and exists (
    select 1 from public.contracts c
     where c.id <> new.id and c.status = 'active' and c.vendor_org_id = new.vendor_org_id and c.site_id = new.site_id
       and (c.ends_on is null or new.starts_on is null or c.ends_on >= new.starts_on)
       and (new.ends_on is null or c.starts_on is null or new.ends_on >= c.starts_on)
       and private.contract_days(c.brief_id, c.brief_version) && private.contract_days(new.brief_id, new.brief_version)) then
    raise exception 'This vendor already has an active contract at this site on those days. End or change that one before accepting another.';
  end if;
  return new;
end;
$$;
revoke execute on function private.one_active_contract_per_site() from public, anon, authenticated;
create trigger contracts_one_active_per_site before insert or update of status, starts_on, ends_on on public.contracts
  for each row execute function private.one_active_contract_per_site();
