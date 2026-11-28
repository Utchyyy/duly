-- Audit scores in the vendor score and in the Enterprise's monthly SLA pack.
--
-- * The vendor score can now include the average audit score (`audit` in policies.ranking_weights). The default weights do not carry the key,
--   so nothing changes until Duly sets one; the score divides by the weights that apply, so it is left out until a visit has been audited.
--   A vendor records its own audits, so Duly decides whether, and how much, they count towards ranking. Rework visits are not counted.
--   A trigger recomputes the vendor's score when an audit is recorded or redone.
-- * The pack gains two columns on every row, at the end: `audited_visits` (visits with a scored audit) and `audit_score` (their average, out of 100).
--   A month frozen earlier does not have them (it is stored as it was); the app shows a dash for those. New snapshots carry them.

alter table public.vendor_scores add column audit_score_rate numeric(5,2);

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
  audited_visits integer, audit_score numeric)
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
         r.audited::integer, round(r.audit_avg, 1)
    from r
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
  audited_visits integer, audit_score numeric)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not (private.is_platform_admin() or private.is_member(p_enterprise)) then raise exception 'Not allowed to see this Enterprise''s reports'; end if;
  return query select * from private.sla_pack_rows(p_enterprise, p_month);
end;
$$;

create or replace function private.recompute_vendor_score(p_vendor uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  v_w jsonb;
  v_tier smallint;
  v_met numeric; v_judged numeric;
  v_visits numeric; v_ontime numeric; v_ftr numeric; v_complained numeric;
  v_planned numeric; v_ticked numeric;
  v_buyers numeric; v_repeat numeric;
  r_met numeric; r_on numeric; r_ftr numeric; r_plan numeric; r_disp numeric; r_rep numeric;
  w_met numeric; w_on numeric; w_ftr numeric; w_plan numeric; w_disp numeric; w_rep numeric; w_ver numeric;
  v_total numeric;
  r_aud numeric; w_aud numeric;
begin
  select coalesce(p.ranking_weights, '{"standards_met":0.25,"right_first_time":0.15,"on_time":0.2,"plan_followed":0.05,"dispute_free":0.1,"repeat_clients":0.1,"verification":0.15}'::jsonb),
         o.verification_tier
    into v_w, v_tier
  from public.organisations o
  left join public.policies p on p.market = o.market and p.segment = coalesce(o.segment, 'sme')
  where o.id = p_vendor;

  -- Client verdicts: the brief's standards and the plan's cleaning areas (rework visits are not counted).
  select count(*) filter (where verdict = 'met'), count(*) filter (where verdict is not null)
    into v_met, v_judged
  from (
    select ar.verdict::text as verdict from public.area_results ar join public.jobs j on j.id = ar.job_id
     where j.vendor_org_id = p_vendor and j.rework_of_issue is null
    union all
    select pr.verdict::text from public.plan_results pr join public.jobs j on j.id = pr.job_id
     where j.vendor_org_id = p_vendor and j.rework_of_issue is null
  ) x;

  -- Per-visit measures, from the same function the vendor and Duly read.
  select count(*), count(*) filter (where m.on_time), count(*) filter (where m.first_time_right),
         count(*) filter (where m.complaints > 0),
         coalesce(sum(m.planned_areas), 0), coalesce(sum(least(m.ticked_areas, m.planned_areas)), 0)
    into v_visits, v_ontime, v_ftr, v_complained, v_planned, v_ticked
  from public.jobs j, lateral private.visit_metrics(j.id) m
  where j.vendor_org_id = p_vendor and j.rework_of_issue is null;

  select count(*), count(*) filter (where n >= 2) into v_buyers, v_repeat
  from (select buyer_org_id, count(*) n from public.jobs
        where vendor_org_id = p_vendor and status in ('quality_verified', 'paid') and rework_of_issue is null group by buyer_org_id) b;

  -- Quality audits (rework visits are not counted): the average audit score, as a share of 100. Left out until a visit has been audited.
  select avg(qa.score) / 100 into r_aud
    from public.quality_audits qa join public.jobs j on j.id = qa.job_id
   where qa.vendor_org_id = p_vendor and j.rework_of_issue is null and qa.score is not null;

  r_met := case when v_judged > 0 then v_met / v_judged end;
  r_on := case when v_visits > 0 then v_ontime / v_visits end;
  r_ftr := case when v_visits > 0 then v_ftr / v_visits end;
  r_plan := case when v_planned > 0 then v_ticked / v_planned end;
  r_disp := case when v_visits > 0 then v_complained / v_visits end;
  r_rep := case when v_buyers > 0 then v_repeat / v_buyers end;

  w_met := coalesce((v_w ->> 'standards_met')::numeric, 0);
  w_on := coalesce((v_w ->> 'on_time')::numeric, 0);
  w_ftr := coalesce((v_w ->> 'right_first_time')::numeric, 0);
  w_plan := case when r_plan is null then 0 else coalesce((v_w ->> 'plan_followed')::numeric, 0) end;
  w_disp := coalesce((v_w ->> 'dispute_free')::numeric, 0);
  w_rep := coalesce((v_w ->> 'repeat_clients')::numeric, 0);
  w_ver := coalesce((v_w ->> 'verification')::numeric, 0);
  w_aud := case when r_aud is null then 0 else coalesce((v_w ->> 'audit')::numeric, 0) end;
  v_total := w_met + w_on + w_ftr + w_plan + w_disp + w_rep + w_ver + w_aud;

  insert into public.vendor_scores (org_id, quality_score, standards_met_rate, on_time_rate, dispute_rate,
                                    repeat_client_rate, right_first_time_rate, plan_followed_rate, audit_score_rate, jobs_completed, computed_at)
  values (
    p_vendor,
    case when v_total > 0 then round(100 * (
      w_met * coalesce(r_met, 0)
      + w_on * coalesce(r_on, 0)
      + w_ftr * coalesce(r_ftr, 0)
      + w_plan * coalesce(r_plan, 0)
      + w_disp * (1 - coalesce(r_disp, 0))
      + w_rep * coalesce(r_rep, 0)
      + w_ver * (v_tier::numeric / 3)
      + w_aud * coalesce(r_aud, 0)
    ) / v_total, 2) end,
    round(100 * r_met, 2), round(100 * r_on, 2), round(100 * r_disp, 2), round(100 * r_rep, 2),
    round(100 * r_ftr, 2), round(100 * r_plan, 2), round(100 * r_aud, 2),
    (select count(*) from public.jobs where vendor_org_id = p_vendor and status in ('quality_verified', 'paid') and rework_of_issue is null),
    now()
  )
  on conflict (org_id) do update set
    quality_score = excluded.quality_score, standards_met_rate = excluded.standards_met_rate,
    on_time_rate = excluded.on_time_rate, dispute_rate = excluded.dispute_rate,
    repeat_client_rate = excluded.repeat_client_rate, right_first_time_rate = excluded.right_first_time_rate,
    plan_followed_rate = excluded.plan_followed_rate, audit_score_rate = excluded.audit_score_rate, jobs_completed = excluded.jobs_completed,
    computed_at = excluded.computed_at;
end;
$$;

-- Recompute the vendor's score when an audit is recorded or redone. A problem here is only a warning.
create function private.recompute_score_on_audit()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  begin
    perform private.recompute_vendor_score(new.vendor_org_id);
  exception when others then
    raise warning 'recomputing the vendor score after an audit failed: %', sqlerrm;
  end;
  return null;
end;
$$;
create trigger quality_audits_rescore after insert or update of score on public.quality_audits
  for each row execute function private.recompute_score_on_audit();

revoke execute on function private.sla_pack_rows(uuid, date), private.recompute_score_on_audit() from public, anon, authenticated;
revoke execute on function public.enterprise_sla_pack(uuid, date) from public, anon;
grant execute on function public.enterprise_sla_pack(uuid, date) to authenticated;
