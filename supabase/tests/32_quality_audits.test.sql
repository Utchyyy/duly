-- Vendor quality audits: who may record one, how the score is worked out, and what an Enterprise does and does not see.
do $$
declare
  f jsonb; job uuid; ent uuid; owner uuid; vendor_u uuid; crew uuid; outsider uuid := tests.mk_user('outsider');
  items jsonb; a1 text; a2 text; a2n text; np bigint; audit uuid; r record; n bigint; failed text[];
begin
  f := tests.book_job('enterprise', array['mon','tue','wed','thu','fri','sat','sun'], '09:00');
  job := (f ->> 'job')::uuid; ent := (f ->> 'buyer_org')::uuid; owner := (f ->> 'buyer')::uuid; vendor_u := (f ->> 'vendor')::uuid; crew := (f ->> 'crew')::uuid;
  select min(item_id), max(item_id) into a1, a2 from private.job_planned_rows(job);
  select count(*) into np from private.job_planned_rows(job);
  select item_name into a2n from private.job_planned_rows(job) where item_id = a2;
  perform tests.ok(a1 is not null and a1 <> a2, 'the visit has at least two planned areas to audit');
  items := jsonb_build_array(jsonb_build_object('item_id', a1, 'result', 'pass'), jsonb_build_object('item_id', a2, 'result', 'fail', 'note', 'streaks on glass'));

  -- Not before the visit is finished.
  perform tests.as_user(vendor_u);
  perform tests.throws(format('select public.record_quality_audit(%L, %L::jsonb)', job, items), '%finished%', 'a visit that has not happened cannot be audited');
  perform tests.as_su(); perform tests.crew_completes(f);

  -- Who may.
  perform tests.as_user(crew);
  perform tests.throws(format('select public.record_quality_audit(%L, %L::jsonb)', job, items), '%Not allowed%', 'crew cannot audit');
  perform tests.as_user(owner);
  perform tests.throws(format('select public.record_quality_audit(%L, %L::jsonb)', job, items), '%Not allowed%', 'nor can the Enterprise');
  perform tests.as_user(outsider);
  perform tests.throws(format('select public.record_quality_audit(%L, %L::jsonb)', job, items), '%Not allowed%', 'nor a stranger');

  -- Bad input.
  perform tests.as_user(vendor_u);
  perform tests.throws(format('select public.record_quality_audit(%L, ''[]''::jsonb)', job), '%at least one%', 'an empty audit is refused');
  perform tests.throws(format('select public.record_quality_audit(%L, %L::jsonb)', job, '[{"item_id":"nope","result":"pass"}]'), '%not planned%', 'an area the visit does not plan is refused');
  perform tests.throws(format('select public.record_quality_audit(%L, %L::jsonb)', job, jsonb_build_array(jsonb_build_object('item_id', a1, 'result', 'great'))), '%pass, fail or na%', 'a made-up result is refused');
  perform tests.eq((select count(*) from public.quality_audits), 0::bigint, 'nothing was saved by the refused attempts');

  -- Recording, and the score.
  audit := public.record_quality_audit(job, items, '  Glass needs a second pass  ');
  select * into r from public.quality_audits where id = audit;
  perform tests.eq(r.score, 50.0::numeric, 'one pass and one fail is 50');
  perform tests.eq(r.note, 'Glass needs a second pass', 'the note is trimmed');
  perform tests.eq(r.auditor, vendor_u, 'the auditor is the signed-in person');
  perform tests.eq((select count(*) from public.quality_audit_items where audit_id = audit), 2::bigint, 'one row per area');
  perform tests.eq((select item_name from public.quality_audit_items where audit_id = audit and result = 'fail'), a2n, 'the area name comes from the plan');

  -- Redoing replaces, not duplicates; "na" is left out of the score.
  items := jsonb_build_array(jsonb_build_object('item_id', a1, 'result', 'pass'), jsonb_build_object('item_id', a2, 'result', 'na'));
  perform tests.eq(public.record_quality_audit(job, items), audit, 'a second audit of the same visit updates the first');
  perform tests.eq((select score from public.quality_audits where id = audit), 100.0::numeric, 'not applicable areas do not count against the score');
  perform tests.eq((select count(*) from public.quality_audits), 1::bigint, 'still one audit for the visit');
  perform tests.as_su();
  perform tests.ok((select count(*) from public.audit_log where table_name = 'quality_audits' and op = 'INSERT') = 1 and (select count(*) from public.audit_log where table_name = 'quality_audits' and op = 'UPDATE') >= 2, 'and the audit trail kept the first record and the redo');
  perform tests.as_user(vendor_u);
  items := jsonb_build_array(jsonb_build_object('item_id', a1, 'result', 'pass'), jsonb_build_object('item_id', a2, 'result', 'fail', 'note', 'streaks'));
  perform public.record_quality_audit(job, items, 'internal note');

  perform tests.eq((select count(*) from public.quality_audit_areas(job)), np, 'the form lists every planned area, marked or not');
  perform tests.eq((select result from public.quality_audit_areas(job) where item_id = a2), 'fail', 'with the earlier mark');
  perform tests.as_user(crew);
  perform tests.throws(format('select * from public.quality_audit_areas(%L)', job), '%Not allowed%', 'crew cannot open the form');
  perform tests.as_user(vendor_u);

  -- Who reads what.
  select count(*) into n from public.quality_audits; perform tests.eq(n, 1::bigint, 'vendor staff read their audit');
  perform tests.eq((select count(*) from public.vendor_quality_audits((f ->> 'vendor_org')::uuid, current_date - 1, current_date + 30)), 1::bigint, 'the vendor list shows it');
  perform tests.eq((select note from public.vendor_quality_audits((f ->> 'vendor_org')::uuid, current_date - 1, current_date + 30)), 'internal note', 'with the note');
  perform tests.as_user(crew);
  perform tests.eq((select count(*) from public.quality_audits), 0::bigint, 'crew read no audits');
  perform tests.throws(format('select * from public.vendor_quality_audits(%L, current_date - 1, current_date + 30)', f ->> 'vendor_org'), '%Not allowed%', 'nor the vendor list');
  perform tests.as_user(owner);
  perform tests.eq((select count(*) from public.quality_audits), 0::bigint, 'the Enterprise reads the table directly: nothing');
  select * into r from public.enterprise_quality_audits(ent, current_date - 1, current_date + 30);
  perform tests.eq(r.score, 50.0::numeric, 'but its own view gives the score');
  perform tests.eq(r.failed_areas, array[a2n], 'and the area that failed');
  perform tests.ok(to_jsonb(r)::text not like '%internal note%' and to_jsonb(r)::text not like '%streaks%' and not (to_jsonb(r) ? 'auditor'), 'with no note and no auditor');
  perform tests.as_user(outsider);
  perform tests.throws(format('select * from public.enterprise_quality_audits(%L, current_date - 1, current_date + 30)', ent), '%Not allowed%', 'another person cannot read the Enterprise view');
  perform tests.as_anon();
  perform tests.throws(format('select public.record_quality_audit(%L, ''[]''::jsonb)', job), '%denied%', 'signed-out visitors cannot audit');
  perform tests.as_su();
end $$;
