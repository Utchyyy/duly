-- Rotas, auto-rolling visits, and rota import (Clean-Fit Ops).
--
-- * Rolling: a contract can be set to keep its visits booked N weeks ahead (`contracts.roll_ahead_weeks`, 0 = off, the default, so nothing
--   starts booking by itself until someone switches it on). A daily scan (`private.roll_visits`) tops each such active contract up with the
--   same generator `schedule_visits` uses (`private.generate_visits`), which now also stops at the contract's end date.
-- * Rota: the standing crew for a contract on each weekday (`rota_slots`, lead or crew). Every new visit of the contract is given that
--   weekday's crew by a trigger, and changing the rota applies to the visits not yet started. A cleaner is told about each visit as before.
--   The rota is the vendor's own: the Enterprise never sees it, and no pay appears anywhere.
-- * Import: `import_rota` takes rows (site, weekday, email, role) from a file the vendor chose, checks every row, and saves them all or, if any
--   row is wrong, none. It only matches sites of the vendor's own active contracts and cleaners in its own team.

alter table public.contracts add column roll_ahead_weeks smallint not null default 0 check (roll_ahead_weeks between 0 and 12);

create table public.rota_slots (
  id uuid primary key default gen_random_uuid(),
  vendor_org_id uuid not null references public.organisations(id) on delete cascade,
  contract_id uuid not null references public.contracts(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  weekday text not null check (weekday in ('mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun')),
  role text not null default 'crew' check (role in ('lead', 'crew')),
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (contract_id, user_id, weekday)
);
create index rota_slots_vendor_idx on public.rota_slots (vendor_org_id);
create index rota_slots_user_idx on public.rota_slots (user_id);
create index rota_slots_created_by_idx on public.rota_slots (created_by);
alter table public.rota_slots enable row level security;
-- The vendor's staff and Duly read the whole rota; a cleaner reads their own slots. Every write goes through the functions below.
create policy "rota readable" on public.rota_slots for select to authenticated
  using (private.is_vendor_staff(vendor_org_id) or private.is_platform_admin() or user_id = (select auth.uid()));
create trigger audit_rota_slots after insert or update or delete on public.rota_slots for each row execute function private.audit_row();

create function private.generate_visits(p_contract uuid, p_weeks integer)
returns integer language plpgsql security definer set search_path = ''
as $$
declare
  c public.contracts;
  v public.brief_versions;
  v_total numeric;
  v_tz text;
  v_pol public.policies;
  v_minutes numeric;
  v_day date;
  v_start timestamptz;
  v_job uuid;
  n integer := 0;
begin
  select * into c from public.contracts where id = p_contract;
  if not found then raise exception 'Contract not found'; end if;
  if c.status <> 'active' then raise exception 'This contract is %', c.status; end if;
  select * into v from public.brief_versions where brief_id = c.brief_id and version = c.brief_version;
  if v.preferred_days is null or cardinality(v.preferred_days) = 0 or v.preferred_start is null then
    raise exception 'This brief has no visit days and start time set';
  end if;
  select q.total into v_total from public.quotes q where q.id = c.quote_id;
  select m.timezone into v_tz from public.organisations o join public.markets m on m.code = o.market where o.id = c.buyer_org_id;
  v_pol := private.policy_for_org(c.buyer_org_id);
  v_minutes := greatest(private.schedule_minutes(c.brief_id, c.brief_version), 30);

  for v_day in
    select d::date from generate_series(greatest(current_date + 1, coalesce(c.starts_on, current_date + 1)),
                                        current_date + least(greatest(p_weeks, 1), 12) * 7, interval '1 day') d
  loop
    if lower(to_char(v_day, 'dy')) = any (v.preferred_days) and (c.ends_on is null or v_day <= c.ends_on) then
      v_start := (v_day + v.preferred_start) at time zone v_tz;
      if not exists (
        select 1 from public.jobs j
        where j.contract_id = c.id and (j.scheduled_start at time zone v_tz)::date = v_day and j.status <> 'cancelled'
      ) then
        insert into public.jobs (buyer_org_id, vendor_org_id, site_id, brief_id, brief_version, contract_id, quote_id,
                                 status, scheduled_start, scheduled_end, value, currency)
        values (c.buyer_org_id, c.vendor_org_id, c.site_id, c.brief_id, c.brief_version, c.id, c.quote_id,
                'matched', v_start, v_start + make_interval(mins => v_minutes::integer), v_total, c.currency)
        returning id into v_job;
        insert into public.job_events (job_id, kind, data) values (v_job, 'status_change', jsonb_build_object('to', 'matched', 'recurring', true));
        if v_pol.payment_model = 'escrow_one_off' then
          insert into public.payments (job_id, contract_id, kind, amount, currency, provider, status, due_at, note)
          values (v_job, c.id, 'escrow_hold', v_total, c.currency, 'manual', 'pending', v_start, 'Client pays into escrow before the clean');
        end if;
        n := n + 1;
      end if;
    end if;
  end loop;
  return n;
end;
$$;

create or replace function public.schedule_visits(p_contract uuid, p_weeks integer default 4)
returns integer language plpgsql security definer set search_path = ''
as $$
declare c public.contracts;
begin
  select * into c from public.contracts where id = p_contract;
  if not found then raise exception 'Contract not found'; end if;
  if not (private.has_org_role(c.buyer_org_id, array['owner', 'approver']::public.member_role[])
          or private.is_vendor_staff(c.vendor_org_id) or private.is_platform_admin()) then
    raise exception 'Not allowed to schedule visits for this contract';
  end if;
  return private.generate_visits(p_contract, p_weeks);
end;
$$;

-- Give a new visit of a contract its weekday's standing crew.
create function private.assign_from_rota()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  begin
    if new.contract_id is not null and new.rework_of_issue is null and new.status <> 'cancelled' then
      insert into public.job_assignments (job_id, user_id, role)
      select new.id, s.user_id, s.role from public.rota_slots s
       where s.contract_id = new.contract_id and s.weekday = private.job_weekday(new.id)
      on conflict (job_id, user_id) do nothing;
    end if;
  exception when others then
    raise warning 'assigning the rota crew failed: %', sqlerrm;
  end;
  return null;
end;
$$;
create trigger jobs_assign_from_rota after insert on public.jobs for each row execute function private.assign_from_rota();

-- Put a cleaner on a contract's weekday and give them the visits not yet started. Used by the rota screen and the import.
create function private.put_rota_slot(p_contract uuid, p_user uuid, p_weekday text, p_role text)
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
     and private.job_weekday(j.id) = p_weekday
  on conflict (job_id, user_id) do update set role = excluded.role;
end;
$$;

create function public.set_rota_slot(p_contract uuid, p_user uuid, p_weekday text, p_role text default 'crew')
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
  perform private.put_rota_slot(p_contract, p_user, p_weekday, p_role);
end;
$$;

-- Take a cleaner off a weekday, and off the visits on it that have not started.
create function public.clear_rota_slot(p_slot uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare s public.rota_slots;
begin
  select * into s from public.rota_slots where id = p_slot;
  if not found or not (private.is_vendor_staff(s.vendor_org_id) or private.is_platform_admin()) then raise exception 'Not allowed to change this rota'; end if;
  delete from public.rota_slots where id = p_slot;
  delete from public.job_assignments a using public.jobs j
   where a.job_id = j.id and a.user_id = s.user_id and j.contract_id = s.contract_id and j.status in ('requested', 'matched')
     and j.scheduled_start > now() and private.job_weekday(j.id) = s.weekday;
end;
$$;

-- Switch rolling on or off for a contract: the weeks to keep booked ahead (0 = off). Books them now. The vendor's staff, the client's owner or approvers, or Duly.
create function public.set_contract_rolling(p_contract uuid, p_weeks integer)
returns integer language plpgsql security definer set search_path = ''
as $$
declare c public.contracts;
begin
  select * into c from public.contracts where id = p_contract for update;
  if not found then raise exception 'Contract not found'; end if;
  if not (private.has_org_role(c.buyer_org_id, array['owner', 'approver']::public.member_role[]) or private.is_vendor_staff(c.vendor_org_id) or private.is_platform_admin()) then
    raise exception 'Not allowed to change this contract';
  end if;
  if p_weeks is null or p_weeks < 0 or p_weeks > 12 then raise exception 'Choose from 0 to 12 weeks'; end if;
  update public.contracts set roll_ahead_weeks = p_weeks where id = p_contract;
  if p_weeks > 0 and c.status = 'active' then return private.generate_visits(p_contract, p_weeks); end if;
  return 0;
end;
$$;

-- The daily scan: top every rolling, active contract up to its horizon. One contract failing never stops the others.
create function private.roll_visits()
returns integer language plpgsql security definer set search_path = ''
as $$
declare r record; v_made integer := 0;
begin
  for r in select c.id, c.roll_ahead_weeks from public.contracts c
            where c.status = 'active' and c.roll_ahead_weeks > 0 and (c.ends_on is null or c.ends_on >= current_date) loop
    begin
      v_made := v_made + private.generate_visits(r.id, r.roll_ahead_weeks);
    exception when others then
      raise warning 'rolling visits for contract % failed: %', r.id, sqlerrm;
    end;
  end loop;
  return v_made;
end;
$$;

-- Import a rota. p_rows is [{line, site, weekday, email, role}]. Every row is checked against the vendor's own contracts and team; the rows are
-- saved only when all of them pass and p_dry_run is false. Vendor staff of p_vendor, or Duly.
create function public.import_rota(p_vendor uuid, p_rows jsonb, p_dry_run boolean default true)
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

revoke execute on function private.generate_visits(uuid, integer), private.assign_from_rota(), private.put_rota_slot(uuid, uuid, text, text),
  private.roll_visits() from public, anon, authenticated;
revoke all on function public.set_rota_slot(uuid, uuid, text, text), public.clear_rota_slot(uuid), public.set_contract_rolling(uuid, integer),
  public.import_rota(uuid, jsonb, boolean) from public, anon;
grant execute on function public.set_rota_slot(uuid, uuid, text, text), public.clear_rota_slot(uuid), public.set_contract_rolling(uuid, integer),
  public.import_rota(uuid, jsonb, boolean) to authenticated;

-- Top contracts up once a day where pg_cron is available; elsewhere (the test database) the scan is called directly.
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron;
    if exists (select 1 from cron.job where jobname = 'duly-roll-visits') then
      perform cron.unschedule('duly-roll-visits');
    end if;
    perform cron.schedule('duly-roll-visits', '30 3 * * *', 'select private.roll_visits()');
  end if;
end $$;
