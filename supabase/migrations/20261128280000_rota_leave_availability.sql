-- Leave and availability on the rota (Clean-Fit Ops).
--
-- * Availability: the weekdays a cleaner cannot work for a vendor (`crew_unavailable_days`). The rota refuses to put them on such a day, and an import
--   row for it is refused with a reason. A weekly pattern cannot be set over a day the cleaner is already rota'd on: take them off that day first.
-- * Leave: date ranges a cleaner is away (`crew_leave`, at most a year each). While they are away the rota does not give them visits, new or
--   already booked: adding leave takes them off the visits in the range that have not started (the function says how many), and those visits show on
--   the dispatch board as needing a cleaner like any other. A visit under way or finished is never touched.
-- Both belong to the vendor: its staff and Duly read them, a cleaner reads their own, the Enterprise reads none. A note on leave is internal.

create table public.crew_unavailable_days (
  vendor_org_id uuid not null references public.organisations(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  weekday text not null check (weekday in ('mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun')),
  primary key (vendor_org_id, user_id, weekday)
);
create index crew_unavailable_days_user_idx on public.crew_unavailable_days (user_id);
alter table public.crew_unavailable_days enable row level security;
create policy "availability readable" on public.crew_unavailable_days for select to authenticated
  using (private.is_vendor_staff(vendor_org_id) or private.is_platform_admin() or user_id = (select auth.uid()));

create table public.crew_leave (
  id uuid primary key default gen_random_uuid(),
  vendor_org_id uuid not null references public.organisations(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  starts_on date not null,
  ends_on date not null,
  note text check (note is null or length(note) <= 200),
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  check (ends_on >= starts_on and ends_on - starts_on <= 365)
);
create index crew_leave_vendor_idx on public.crew_leave (vendor_org_id, starts_on);
create index crew_leave_user_idx on public.crew_leave (user_id);
create index crew_leave_created_by_idx on public.crew_leave (created_by);
alter table public.crew_leave enable row level security;
create policy "leave readable" on public.crew_leave for select to authenticated
  using (private.is_vendor_staff(vendor_org_id) or private.is_platform_admin() or user_id = (select auth.uid()));
create trigger audit_crew_leave after insert or update or delete on public.crew_leave for each row execute function private.audit_row();

-- The local calendar day of a visit (in the buyer's market timezone, the same clock as the weekday).
create function private.job_local_date(p_job uuid)
returns date language sql stable security definer set search_path = ''
as $$
  select (j.scheduled_start at time zone coalesce((select m.timezone from public.organisations o join public.markets m on m.code = o.market where o.id = j.buyer_org_id), 'UTC'))::date
    from public.jobs j where j.id = p_job;
$$;

-- Is this cleaner free to be given the visit: not on leave that day, and the weekday is not one they cannot work?
create function private.cleaner_free_for_job(p_vendor uuid, p_user uuid, p_job uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select not exists (select 1 from public.crew_leave l where l.vendor_org_id = p_vendor and l.user_id = p_user and private.job_local_date(p_job) between l.starts_on and l.ends_on)
     and not exists (select 1 from public.crew_unavailable_days d where d.vendor_org_id = p_vendor and d.user_id = p_user and d.weekday = private.job_weekday(p_job));
$$;

-- The rota gives a new visit the weekday's crew, leaving out anyone away or unavailable.
create or replace function private.assign_from_rota()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  begin
    if new.contract_id is not null and new.rework_of_issue is null and new.status <> 'cancelled' then
      insert into public.job_assignments (job_id, user_id, role)
      select new.id, s.user_id, s.role from public.rota_slots s
       where s.contract_id = new.contract_id and s.weekday = private.job_weekday(new.id)
         and private.cleaner_free_for_job(s.vendor_org_id, s.user_id, new.id)
      on conflict (job_id, user_id) do nothing;
    end if;
  exception when others then
    raise warning 'assigning the rota crew failed: %', sqlerrm;
  end;
  return null;
end;
$$;

-- Putting a cleaner on a weekday gives them the visits not yet started, except the ones they are away for.
create or replace function private.put_rota_slot(p_contract uuid, p_user uuid, p_weekday text, p_role text)
returns void language plpgsql security definer set search_path = ''
as $$
declare c public.contracts;
begin
  select * into c from public.contracts where id = p_contract;
  insert into public.rota_slots (vendor_org_id, contract_id, user_id, weekday, role)
  values (c.vendor_org_id, p_contract, p_user, p_weekday, p_role)
  on conflict (contract_id, user_id, weekday) do update set role = excluded.role;
  insert into public.job_assignments (job_id, user_id, role)
  select j.id, p_user, p_role from public.jobs j
   where j.contract_id = p_contract and j.status in ('requested', 'matched') and j.scheduled_start > now() and j.rework_of_issue is null
     and private.job_weekday(j.id) = p_weekday and private.cleaner_free_for_job(c.vendor_org_id, p_user, j.id)
  on conflict (job_id, user_id) do update set role = excluded.role;
end;
$$;

create or replace function public.set_rota_slot(p_contract uuid, p_user uuid, p_weekday text, p_role text default 'crew')
returns void language plpgsql security definer set search_path = ''
as $$
declare c public.contracts;
begin
  select * into c from public.contracts where id = p_contract;
  if not found or not (private.is_vendor_staff(c.vendor_org_id) or private.is_platform_admin()) then raise exception 'Not allowed to change this rota'; end if;
  if c.status <> 'active' then raise exception 'This contract is %', c.status; end if;
  if p_weekday not in ('mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun') then raise exception 'Weekday must be mon, tue, wed, thu, fri, sat or sun'; end if;
  if p_role not in ('lead', 'crew') then raise exception 'Role must be lead or crew'; end if;
  if not exists (select 1 from public.memberships m where m.org_id = c.vendor_org_id and m.user_id = p_user and m.role = 'operative') then
    raise exception 'That person is not a cleaner in your team';
  end if;
  if exists (select 1 from public.crew_unavailable_days d where d.vendor_org_id = c.vendor_org_id and d.user_id = p_user and d.weekday = p_weekday) then
    raise exception 'That cleaner is not available on that weekday';
  end if;
  perform private.put_rota_slot(p_contract, p_user, p_weekday, p_role);
end;
$$;

create or replace function public.import_rota(p_vendor uuid, p_rows jsonb, p_dry_run boolean default true)
returns table (line integer, ok boolean, message text)
language plpgsql security definer set search_path = ''
as $$
declare
  x jsonb; v_line integer; v_wd text; v_role text; v_contract uuid; v_user uuid; n integer; v_bad boolean := false;
  v_c uuid[] := '{}'; v_u uuid[] := '{}'; v_w text[] := '{}'; v_r text[] := '{}'; i integer;
begin
  if not (private.is_vendor_staff(p_vendor) or private.is_platform_admin()) then raise exception 'Not allowed to import a rota for this vendor'; end if;
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then raise exception 'There are no rows to import'; end if;
  if jsonb_array_length(p_rows) > 500 then raise exception 'Import at most 500 rows at a time'; end if;
  for x in select * from jsonb_array_elements(p_rows) loop
    v_line := coalesce((x ->> 'line')::integer, 0);
    v_wd := lower(left(trim(coalesce(x ->> 'weekday', '')), 3));
    v_role := lower(trim(coalesce(nullif(x ->> 'role', ''), 'crew')));
    v_contract := null; v_user := null;
    line := v_line; ok := false;
    if v_wd not in ('mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun') then message := 'The weekday is not one of Monday to Sunday';
    elsif v_role not in ('lead', 'crew') then message := 'The role must be lead or crew (or empty for crew)';
    else
      select count(*), min(c.id::text)::uuid into n, v_contract from public.contracts c join public.sites s on s.id = c.site_id
       where c.vendor_org_id = p_vendor and c.status = 'active' and lower(trim(s.name)) = lower(trim(coalesce(x ->> 'site', '')));
      if n = 0 then message := format('No active contract at a site called "%s"', left(coalesce(x ->> 'site', ''), 60));
      elsif n > 1 then message := format('More than one active contract at "%s"', left(coalesce(x ->> 'site', ''), 60));
      else
        select m.user_id into v_user from public.memberships m join auth.users u on u.id = m.user_id
         where m.org_id = p_vendor and m.role = 'operative' and lower(u.email) = lower(trim(coalesce(x ->> 'email', ''))) limit 1;
        if v_user is null then message := format('No cleaner in your team with the email "%s"', left(coalesce(x ->> 'email', ''), 80));
        elsif exists (select 1 from public.crew_unavailable_days d where d.vendor_org_id = p_vendor and d.user_id = v_user and d.weekday = v_wd) then
          message := format('That cleaner is not available on %ss', (array['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'])[(position(v_wd in 'montuewedthufrisatsun') - 1) / 3 + 1]);
        else
          ok := true; message := 'Ready';
          v_c := v_c || v_contract; v_u := v_u || v_user; v_w := v_w || v_wd; v_r := v_r || v_role;
        end if;
      end if;
    end if;
    if not ok then v_bad := true; end if;
    return next;
  end loop;
  if not p_dry_run and not v_bad then
    for i in 1 .. coalesce(cardinality(v_c), 0) loop
      perform private.put_rota_slot(v_c[i], v_u[i], v_w[i], v_r[i]);
    end loop;
  end if;
  return;
end;
$$;

-- Set the weekdays a cleaner cannot work (replacing the list). Not over a weekday they are on the rota for. Vendor staff, or Duly.
create function public.set_unavailable_days(p_vendor uuid, p_user uuid, p_days text[])
returns void language plpgsql security definer set search_path = ''
as $$
declare d text;
begin
  if not (private.is_vendor_staff(p_vendor) or private.is_platform_admin()) then raise exception 'Not allowed to change this'; end if;
  if not exists (select 1 from public.memberships m where m.org_id = p_vendor and m.user_id = p_user and m.role = 'operative') then
    raise exception 'That person is not a cleaner in your team';
  end if;
  p_days := coalesce(p_days, '{}');
  foreach d in array p_days loop
    if d not in ('mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun') then raise exception 'Weekday must be mon, tue, wed, thu, fri, sat or sun'; end if;
    if exists (select 1 from public.rota_slots s where s.vendor_org_id = p_vendor and s.user_id = p_user and s.weekday = d) then
      raise exception 'Take that cleaner off the rota for % first', d;
    end if;
  end loop;
  delete from public.crew_unavailable_days where vendor_org_id = p_vendor and user_id = p_user;
  insert into public.crew_unavailable_days (vendor_org_id, user_id, weekday) select p_vendor, p_user, x from unnest(p_days) x on conflict do nothing;
end;
$$;

-- Record leave, and take the cleaner off the visits in it that have not started. Returns how many visits now need cover.
create function public.add_crew_leave(p_vendor uuid, p_user uuid, p_from date, p_to date, p_note text default null)
returns integer language plpgsql security definer set search_path = ''
as $$
declare n integer;
begin
  if not (private.is_vendor_staff(p_vendor) or private.is_platform_admin()) then raise exception 'Not allowed to change this'; end if;
  if not exists (select 1 from public.memberships m where m.org_id = p_vendor and m.user_id = p_user and m.role = 'operative') then
    raise exception 'That person is not a cleaner in your team';
  end if;
  if p_from is null or p_to is null then raise exception 'Give the first and last day of the leave'; end if;
  if p_to < p_from then raise exception 'The last day cannot be before the first'; end if;
  if p_to - p_from > 365 then raise exception 'Leave can be at most a year at a time'; end if;
  insert into public.crew_leave (vendor_org_id, user_id, starts_on, ends_on, note) values (p_vendor, p_user, p_from, p_to, nullif(trim(coalesce(p_note, '')), ''));
  with gone as (
    delete from public.job_assignments a using public.jobs j
     where a.job_id = j.id and a.user_id = p_user and j.vendor_org_id = p_vendor and j.status in ('requested', 'matched') and j.scheduled_start > now()
       and private.job_local_date(j.id) between p_from and p_to
    returning a.job_id)
  select count(*) into n from gone;
  return n;
end;
$$;

create function public.remove_crew_leave(p_leave uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare l public.crew_leave;
begin
  select * into l from public.crew_leave where id = p_leave;
  if not found or not (private.is_vendor_staff(l.vendor_org_id) or private.is_platform_admin()) then raise exception 'Not allowed to change this'; end if;
  delete from public.crew_leave where id = p_leave;
end;
$$;

revoke execute on function private.job_local_date(uuid), private.cleaner_free_for_job(uuid, uuid, uuid) from public, anon, authenticated;
revoke all on function public.set_unavailable_days(uuid, uuid, text[]), public.add_crew_leave(uuid, uuid, date, date, text), public.remove_crew_leave(uuid) from public, anon;
grant execute on function public.set_unavailable_days(uuid, uuid, text[]), public.add_crew_leave(uuid, uuid, date, date, text), public.remove_crew_leave(uuid) to authenticated;
