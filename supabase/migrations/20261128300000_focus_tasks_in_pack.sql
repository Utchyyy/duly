-- Focus tasks in the Enterprise's monthly SLA pack.
--
-- Every pack row (per vendor, and per vendor and site) gains four columns at the end, counting the focus tasks the Enterprise itself asked for at
-- that vendor and site, created in the month (in the Enterprise's market timezone), not cancelled:
--   focus_asked     how many it asked for
--   focus_done      how many are done
--   focus_on_time   how many were done by their time (a task with no time is always on time once done)
--   focus_overdue   how many are still open and past their time right now
-- Tasks the vendor raised for itself are not counted: this is how the vendor answered the Enterprise. A month frozen earlier has no such keys in
-- its stored rows (the app shows nothing for them); new snapshots store them. Only a vendor and site with visits in the month has a row.

drop function public.enterprise_sla_pack(uuid, date);
drop function private.sla_pack_rows(uuid, date);

create function private.sla_pack_rows(p_enterprise uuid, p_month date)
returns table (
  vendor_org_id uuid, vendor_name text, site_id uuid, site_name text, is_vendor_total boolean,
  scheduled_visits integer, due_visits integer, checked_in_visits integer, evidenced_visits integer, evidenced_rate numeric,
  on_time_visits integer, on_time_rate numeric, late_visits integer, missed_visits integer, avg_late_minutes numeric,
  plan_followed_rate numeric, first_time_right_rate numeric,
  complaints integer, complaints_per_100 numeric, open_complaints integer, sla_breaches integer,
  on_time_target numeric, evidenced_target numeric, max_complaints_per_100 numeric,
  on_time_met boolean, evidenced_met boolean, complaints_met boolean,
  audited_visits integer, audit_score numeric,
  focus_asked integer, focus_done integer, focus_on_time integer, focus_overdue integer)
language plpgsql stable security definer set search_path = ''
as $$
declare m0 date := date_trunc('month', p_month)::date;
begin
  if not private.is_enterprise(p_enterprise) then raise exception 'That is not an Enterprise'; end if;
  return query
  with tz as (
    select coalesce((select mk.timezone from public.organisations o join public.markets mk on mk.code = o.market where o.id = p_enterprise), 'UTC') as z),
  v as (
    select j.id as job_id, j.vendor_org_id, vo.name as vendor_name, j.site_id, s.name as site_name, j.status, j.scheduled_start, j.scheduled_end,
           (select min(e.at) from public.job_events e where e.job_id = j.id and e.kind = 'check_in') as ci,
           coalesce(bv.lateness_tolerance_min, (private.policy_for_org(j.buyer_org_id)).lateness_tolerance_min, 15) as tol
      from public.jobs j
      join tz on true
      join public.sites s on s.id = j.site_id
      join public.organisations vo on vo.id = j.vendor_org_id
      left join public.brief_versions bv on bv.brief_id = j.brief_id and bv.version = j.brief_version
     where j.buyer_org_id = p_enterprise and j.status <> 'cancelled' and j.rework_of_issue is null
       and (j.scheduled_start at time zone tz.z)::date >= m0 and (j.scheduled_start at time zone tz.z)::date < (m0 + interval '1 month')::date),
  m as (
    select v.*, x.on_time, x.late_minutes, x.planned_areas, x.ticked_areas, x.photos, x.first_time_right,
           (select count(*) from public.issues i where i.job_id = v.job_id and i.kind <> 'safeguarding') as complaints,
           (select count(*) from public.issues i where i.job_id = v.job_id and i.kind <> 'safeguarding' and i.status <> 'resolved') as open_complaints,
           (select count(*) from public.issues i where i.job_id = v.job_id and i.kind <> 'safeguarding'
              and ((i.resolved_at is not null and i.sla_due_at is not null and i.resolved_at > i.sla_due_at)
                or (i.resolved_at is null and i.status <> 'resolved' and i.sla_due_at is not null and i.sla_due_at < now()))) as breaches,
           (select qa.score from public.quality_audits qa where qa.job_id = v.job_id) as audit_score,
           v.status in ('matched', 'en_route', 'requested') as booked
      from v left join lateral private.visit_metrics(v.job_id) x on true),
  g as (
    select m.vendor_org_id, m.vendor_name, m.site_id, m.site_name, (grouping(m.site_id) = 1) as is_total,
           count(*) as scheduled,
           count(*) filter (where m.scheduled_start <= now()) as due,
           count(*) filter (where m.ci is not null) as checked_in,
           count(*) filter (where m.ci is not null and coalesce(m.photos, 0) > 0 and coalesce(m.ticked_areas, 0) >= coalesce(m.planned_areas, 0)) as evidenced,
           count(*) filter (where m.on_time) as on_time,
           count(*) filter (where (m.ci is not null and not m.on_time)
                               or (m.ci is null and m.booked and now() >= m.scheduled_start + make_interval(mins => m.tol) and now() < m.scheduled_end)) as late,
           count(*) filter (where m.ci is null and m.booked and now() >= m.scheduled_end) as missed,
           avg(m.late_minutes) filter (where m.ci is not null) as avg_late,
           sum(m.ticked_areas) as ticked, sum(m.planned_areas) as planned,
           avg(case when m.first_time_right then 1 else 0 end) filter (where m.ci is not null) as ftr,
           sum(m.complaints) as complaints, sum(m.open_complaints) as open_complaints, sum(m.breaches) as breaches,
           count(m.audit_score) as audited, avg(m.audit_score) as audit_avg
      from m
     group by grouping sets ((m.vendor_org_id, m.vendor_name, m.site_id, m.site_name), (m.vendor_org_id, m.vendor_name))),
  r as (
    select g.*,
           round(g.evidenced::numeric / nullif(g.due, 0), 3) as ev_rate,
           round(g.on_time::numeric / nullif(g.checked_in, 0), 3) as ot_rate,
           round(g.complaints::numeric * 100 / nullif(g.due, 0), 1) as c100
      from g)
  select r.vendor_org_id, r.vendor_name, r.site_id, r.site_name, r.is_total,
         r.scheduled::integer, r.due::integer, r.checked_in::integer, r.evidenced::integer, r.ev_rate,
         r.on_time::integer, r.ot_rate, r.late::integer, r.missed::integer, round(r.avg_late, 1),
         round(r.ticked::numeric / nullif(r.planned, 0), 3), round(r.ftr, 3),
         coalesce(r.complaints, 0)::integer, r.c100, coalesce(r.open_complaints, 0)::integer, coalesce(r.breaches, 0)::integer,
         t.on_time_rate, t.evidenced_rate, t.max_complaints_per_100,
         case when t.on_time_rate is null or r.ot_rate is null then null else r.ot_rate >= t.on_time_rate end,
         case when t.evidenced_rate is null or r.ev_rate is null then null else r.ev_rate >= t.evidenced_rate end,
         case when t.max_complaints_per_100 is null or r.c100 is null then null else r.c100 <= t.max_complaints_per_100 end,
         r.audited::integer, round(r.audit_avg, 1),
         (select count(*) from public.focus_tasks ft join public.sites fs on fs.id = ft.site_id
            where fs.org_id = p_enterprise and ft.vendor_org_id = r.vendor_org_id and (r.is_total or ft.site_id = r.site_id)
              and ft.raised_by_side = 'enterprise' and ft.status <> 'cancelled'
              and (ft.created_at at time zone tz.z)::date >= m0 and (ft.created_at at time zone tz.z)::date < (m0 + interval '1 month')::date)::integer,
         (select count(*) from public.focus_tasks ft join public.sites fs on fs.id = ft.site_id
            where fs.org_id = p_enterprise and ft.vendor_org_id = r.vendor_org_id and (r.is_total or ft.site_id = r.site_id)
              and ft.raised_by_side = 'enterprise' and ft.status <> 'cancelled'
              and (ft.created_at at time zone tz.z)::date >= m0 and (ft.created_at at time zone tz.z)::date < (m0 + interval '1 month')::date and ft.status = 'done')::integer,
         (select count(*) from public.focus_tasks ft join public.sites fs on fs.id = ft.site_id
            where fs.org_id = p_enterprise and ft.vendor_org_id = r.vendor_org_id and (r.is_total or ft.site_id = r.site_id)
              and ft.raised_by_side = 'enterprise' and ft.status <> 'cancelled'
              and (ft.created_at at time zone tz.z)::date >= m0 and (ft.created_at at time zone tz.z)::date < (m0 + interval '1 month')::date and ft.status = 'done' and (ft.due_by is null or ft.done_at <= ft.due_by))::integer,
         (select count(*) from public.focus_tasks ft join public.sites fs on fs.id = ft.site_id
            where fs.org_id = p_enterprise and ft.vendor_org_id = r.vendor_org_id and (r.is_total or ft.site_id = r.site_id)
              and ft.raised_by_side = 'enterprise' and ft.status <> 'cancelled'
              and (ft.created_at at time zone tz.z)::date >= m0 and (ft.created_at at time zone tz.z)::date < (m0 + interval '1 month')::date and ft.status = 'open' and ft.due_by is not null and ft.due_by < now())::integer
    from r
    cross join tz
    left join public.enterprise_sla_targets t on t.enterprise_org_id = p_enterprise
   order by r.vendor_name, r.vendor_org_id, (not r.is_total), r.site_name nulls first, r.site_id;
end;
$$;

create function public.enterprise_sla_pack(p_enterprise uuid, p_month date)
returns table (
  vendor_org_id uuid, vendor_name text, site_id uuid, site_name text, is_vendor_total boolean,
  scheduled_visits integer, due_visits integer, checked_in_visits integer, evidenced_visits integer, evidenced_rate numeric,
  on_time_visits integer, on_time_rate numeric, late_visits integer, missed_visits integer, avg_late_minutes numeric,
  plan_followed_rate numeric, first_time_right_rate numeric,
  complaints integer, complaints_per_100 numeric, open_complaints integer, sla_breaches integer,
  on_time_target numeric, evidenced_target numeric, max_complaints_per_100 numeric,
  on_time_met boolean, evidenced_met boolean, complaints_met boolean,
  audited_visits integer, audit_score numeric,
  focus_asked integer, focus_done integer, focus_on_time integer, focus_overdue integer)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not (private.is_platform_admin() or private.is_member(p_enterprise)) then raise exception 'Not allowed to see this Enterprise''s reports'; end if;
  return query select * from private.sla_pack_rows(p_enterprise, p_month);
end;
$$;

revoke execute on function private.sla_pack_rows(uuid, date) from public, anon, authenticated;
revoke execute on function public.enterprise_sla_pack(uuid, date) from public, anon;
grant execute on function public.enterprise_sla_pack(uuid, date) to authenticated;
