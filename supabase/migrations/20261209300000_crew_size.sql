-- A contract has a crew size: how many cleaners the vendor puts on each visit.
--
-- * `contracts.crew_size` (1 to 20, default 1), set by the vendor's staff or Duly with `set_contract_crew_size`.
-- * `rota_coverage(vendor)`: for each active contract and each weekday it is worked (the brief's visit days), how many cleaners the rota has
--   against how many are needed, worked out here so the Rota screen only displays it.
-- * The dispatch board gains `short_crew`: a visit still to be done that has someone on it but fewer cleaners than the contract's crew size
--   (after `no_crew`, before `crew_clash`). The Enterprise's own views are unchanged: it is told about a visit with nobody on it, not about how
--   the vendor staffs it.

alter table public.contracts add column crew_size smallint not null default 1 check (crew_size between 1 and 20);

create function public.set_contract_crew_size(p_contract uuid, p_size integer)
returns void language plpgsql security definer set search_path = ''
as $$
declare c public.contracts;
begin
  select * into c from public.contracts where id = p_contract;
  if not found or not (private.is_vendor_staff(c.vendor_org_id) or private.is_platform_admin()) then raise exception 'Not allowed to change this contract''s crew size'; end if;
  if p_size is null or p_size < 1 or p_size > 20 then raise exception 'A crew is 1 to 20 cleaners'; end if;
  update public.contracts set crew_size = p_size where id = p_contract;
end;
$$;

create function public.rota_coverage(p_vendor uuid)
returns table (contract_id uuid, weekday text, assigned integer, needed integer)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not (private.is_platform_admin() or private.is_vendor_staff(p_vendor)) then raise exception 'Not allowed to see this vendor''s rota'; end if;
  return query
  select c.id, d.day, (select count(*)::integer from public.rota_slots s where s.contract_id = c.id and s.weekday = d.day), c.crew_size::integer
    from public.contracts c
    join public.brief_versions bv on bv.brief_id = c.brief_id and bv.version = c.brief_version
    cross join lateral unnest(coalesce(bv.preferred_days, '{}'::text[])) as d (day)
   where c.vendor_org_id = p_vendor and c.status = 'active'
   order by c.id, array_position(array['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'], d.day);
end;
$$;

revoke execute on function public.set_contract_crew_size(uuid, integer), public.rota_coverage(uuid) from public, anon;
grant execute on function public.set_contract_crew_size(uuid, integer), public.rota_coverage(uuid) to authenticated;

create or replace function public.dispatch_board(p_vendor uuid, p_from date, p_to date)
returns table (
  job_id uuid, scheduled_start timestamptz, scheduled_end timestamptz, status text, site_name text, town text,
  is_rework boolean, rework_area text, planned_minutes integer, checked_in_at timestamptz, on_site_minutes integer,
  crew jsonb, needs_crew boolean, crew_clash boolean, late_minutes integer, overrunning boolean, held boolean,
  awaiting_client boolean, attention text)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not (private.is_platform_admin() or private.is_vendor_staff(p_vendor)) then raise exception 'Not allowed to see this vendor''s visits'; end if;
  return query
  with base as (
    select j.*, s.name as site_name, s.town as site_town,
           coalesce((select m.timezone from public.organisations o join public.markets m on m.code = o.market where o.id = j.buyer_org_id), 'UTC') as tz,
           (select min(e.at) from public.job_events e where e.job_id = j.id and e.kind = 'check_in') as ci,
           (select max(e.at) from public.job_events e where e.job_id = j.id and e.kind = 'check_out') as co,
           coalesce(bv.lateness_tolerance_min, (private.policy_for_org(j.buyer_org_id)).lateness_tolerance_min, 15) as tol,
           j.status in ('matched', 'en_route', 'on_site', 'in_progress', 'requested') as still_to_do
      from public.jobs j
      join public.sites s on s.id = j.site_id
      left join public.brief_versions bv on bv.brief_id = j.brief_id and bv.version = j.brief_version
     where j.vendor_org_id = p_vendor and j.status <> 'cancelled'),
  shown as (
    select * from base b
     where (b.scheduled_start at time zone b.tz)::date between p_from and p_to
        or (b.still_to_do and (b.scheduled_start at time zone b.tz)::date < p_from)),
  rows as (
    select b.*,
           coalesce((select jsonb_agg(jsonb_build_object('user_id', a.user_id,
                       'name', coalesce(nullif(trim(p.full_name), ''), split_part(u.email, '@', 1)), 'role', a.role) order by a.role desc, a.created_at)
                       from public.job_assignments a join auth.users u on u.id = a.user_id left join public.profiles p on p.id = a.user_id
                      where a.job_id = b.id), '[]'::jsonb) as crew_json,
           not exists (select 1 from public.job_assignments a where a.job_id = b.id) as nobody,
           -- someone is on it, but fewer cleaners than the contract's crew size
           b.status in ('matched', 'requested')
             and exists (select 1 from public.job_assignments a where a.job_id = b.id)
             and (select count(*) from public.job_assignments a where a.job_id = b.id)
                 < coalesce((select c.crew_size from public.contracts c where c.id = b.contract_id), 1) as short,
           b.status in ('matched', 'en_route', 'on_site', 'in_progress', 'requested') and exists (
             select 1 from public.job_assignments a1
               join public.job_assignments a2 on a2.user_id = a1.user_id and a2.job_id <> a1.job_id
               join public.jobs o on o.id = a2.job_id
              where a1.job_id = b.id and o.vendor_org_id = p_vendor
                and o.status in ('matched', 'en_route', 'on_site', 'in_progress', 'requested')
                and o.scheduled_start < b.scheduled_end and b.scheduled_start < o.scheduled_end) as clash
      from shown b)
  select r.id, r.scheduled_start, r.scheduled_end, r.status::text, r.site_name, r.site_town,
         r.rework_of_issue is not null,
         (select i.plan_label from public.issues i where i.id = r.rework_of_issue),
         private.job_planned_minutes(r.id),
         r.ci,
         case when r.ci is null then null else floor(extract(epoch from (coalesce(r.co, now()) - r.ci)) / 60)::integer end,
         r.crew_json,
         r.nobody and r.status in ('matched', 'requested'),
         r.clash,
         case when r.status in ('matched', 'en_route') and r.ci is null and now() >= r.scheduled_start + make_interval(mins => r.tol)
              then floor(extract(epoch from (now() - r.scheduled_start)) / 60)::integer end,
         r.status = 'in_progress' and now() > r.scheduled_end,
         r.status = 'disputed',
         r.status = 'completed',
         case
           when r.status in ('matched', 'en_route') and r.ci is null and now() >= r.scheduled_start + make_interval(mins => r.tol) then 'late'
           when r.nobody and r.status in ('matched', 'requested') then 'no_crew'
           when r.short then 'short_crew'
           when r.clash then 'crew_clash'
           when r.status = 'in_progress' and now() > r.scheduled_end then 'overrunning'
           when r.status = 'disputed' then 'held'
         end
    from rows r
   order by (case
               when r.status in ('matched', 'en_route') and r.ci is null and now() >= r.scheduled_start + make_interval(mins => r.tol) then false
               when r.nobody and r.status in ('matched', 'requested') then false
               when r.short then false
               when r.clash then false
               when r.status = 'in_progress' and now() > r.scheduled_end then false
               when r.status = 'disputed' then false
               else true end),
            r.scheduled_start, r.id;
end;
$$;
