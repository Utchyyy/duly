-- Audit scores in the vendor score and the monthly SLA pack.
do $$
declare
  f jsonb; job uuid; ent uuid; vend uuid; vendor_u uuid; owner uuid; outsider uuid := tests.mk_user('as-outsider');
  a1 text; a2 text; a3 text; items jsonb; s0 numeric; s1 numeric; s2 numeric; r record; v_snap jsonb; m date := date_trunc('month', now() - interval '2 months')::date;
begin
  f := tests.book_job('enterprise', array['mon','tue','wed','thu','fri','sat','sun'], '09:00');
  job := (f ->> 'job')::uuid; ent := (f ->> 'buyer_org')::uuid; vend := (f ->> 'vendor_org')::uuid; vendor_u := (f ->> 'vendor')::uuid; owner := (f ->> 'buyer')::uuid;
  -- The suite shares one database, so start from no audits (earlier tests record some for the same vendor).
  delete from public.quality_audits;
  perform tests.crew_completes(f); perform tests.buyer_approves(f);
  update public.jobs set scheduled_start = (m + 3)::timestamptz + interval '10 hours', scheduled_end = (m + 3)::timestamptz + interval '12 hours' where id = job;
  select min(item_id), max(item_id) into a1, a3 from private.job_planned_rows(job);
  select item_id into a2 from private.job_planned_rows(job) where item_id not in (a1, a3) limit 1;
  perform tests.ok(a1 is not null and a2 is not null and a3 is not null, 'the visit has three planned areas');
  perform private.recompute_vendor_score(vend);
  select quality_score into s0 from public.vendor_scores where org_id = vend;
  perform tests.ok(s0 is not null, 'the vendor has a score before any audit');
  perform tests.ok((select audit_score_rate is null from public.vendor_scores where org_id = vend), 'and no audit rate');
  select * into r from private.sla_pack_rows(ent, m) where is_vendor_total;
  perform tests.eq(r.audited_visits, 0, 'the pack counts no audited visits yet'); perform tests.ok(r.audit_score is null, 'and has no audit score');

  -- Record an audit: 2 pass, 1 fail.
  perform tests.as_user(vendor_u);
  items := jsonb_build_array(jsonb_build_object('item_id', a1, 'result', 'pass'), jsonb_build_object('item_id', a2, 'result', 'fail'), jsonb_build_object('item_id', a3, 'result', 'pass'));
  perform public.record_quality_audit(job, items);
  perform tests.as_su();
  perform tests.eq((select audit_score_rate from public.vendor_scores where org_id = vend), 66.70::numeric, 'recording an audit rescored the vendor: its audit rate is 66.7');
  select quality_score into s1 from public.vendor_scores where org_id = vend;
  perform tests.eq(s1, s0, 'with the default weights (no "audit" key) the quality score does not move');

  -- Duly gives audits a weight.
  update public.policies set ranking_weights = ranking_weights || '{"audit":0.5}'::jsonb;
  perform private.recompute_vendor_score(vend);
  select quality_score into s2 from public.vendor_scores where org_id = vend;
  perform tests.ok(s2 is not null and s2 <> s1 and s2 between 0 and 100, 'once Duly sets a weight the score takes audits into account');
  perform tests.as_user(vendor_u);
  perform public.record_quality_audit(job, jsonb_build_array(jsonb_build_object('item_id', a1, 'result', 'pass'), jsonb_build_object('item_id', a2, 'result', 'pass'), jsonb_build_object('item_id', a3, 'result', 'pass')));
  perform tests.as_su();
  perform tests.eq((select audit_score_rate from public.vendor_scores where org_id = vend), 100.00::numeric, 'redoing the audit rescores again (now 100)');
  perform tests.ok((select quality_score from public.vendor_scores where org_id = vend) > s2, 'and a better audit lifts the weighted score');

  -- The pack.
  select * into r from private.sla_pack_rows(ent, m) where is_vendor_total;
  perform tests.eq(r.audited_visits, 1, 'the pack counts the audited visit'); perform tests.eq(r.audit_score, 100.0::numeric, 'with its average score');
  select * into r from private.sla_pack_rows(ent, m) where not is_vendor_total;
  perform tests.eq(r.audited_visits, 1, 'the site row carries it too'); perform tests.eq(r.audit_score, 100.0::numeric, 'with the same score');
  perform tests.as_user(owner);
  perform tests.eq((select audit_score from public.enterprise_sla_pack(ent, m) where is_vendor_total), 100.0::numeric, 'the Enterprise reads it through its own pack');
  perform tests.as_user(outsider);
  perform tests.throws(format('select * from public.enterprise_sla_pack(%L, %L)', ent, m), '%Not allowed%', 'a stranger still cannot');
  perform tests.as_su();

  -- A frozen month keeps the figure it had.
  perform tests.ok(private.take_sla_snapshot(ent, m, null, 'manual'), 'the month is frozen');
  select pack into v_snap from public.enterprise_sla_snapshots where enterprise_org_id = ent and month = m;
  perform tests.eq((v_snap -> 0 ->> 'audit_score')::numeric, 100.0::numeric, 'the snapshot stored the audit score');
  perform tests.eq((v_snap -> 0 ->> 'audited_visits')::integer, 1, 'and the audited visits');
  perform tests.as_user(vendor_u);
  perform public.record_quality_audit(job, jsonb_build_array(jsonb_build_object('item_id', a1, 'result', 'fail'), jsonb_build_object('item_id', a2, 'result', 'pass')));
  perform tests.as_su();
  select * into r from private.sla_pack_rows(ent, m) where is_vendor_total;
  perform tests.eq(r.audit_score, 50.0::numeric, 'a later redo changes the live figure');
  perform tests.eq((select (pack -> 0 ->> 'audit_score')::numeric from public.enterprise_sla_snapshots where enterprise_org_id = ent and month = m), 100.0::numeric, 'but not the frozen one');
  update public.policies set ranking_weights = ranking_weights - 'audit';
end $$;
