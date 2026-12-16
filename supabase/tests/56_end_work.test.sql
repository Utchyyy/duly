-- End work: unfinished areas are skipped with one reason, the usual finish checks still apply, nothing-ticked is refused.
create function pg_temp.legend() returns jsonb language sql as $$
  select '{"scrub":{"label":"Scrub","minutes":10},"wash":{"label":"Wash","minutes":6},"clean":{"label":"Clean","minutes":3},"mop":{"label":"Mop","minutes":5}}'::jsonb
$$;
create function pg_temp.alldays(m text) returns text language sql as $$
  select format('{"mon":"%1$s","tue":"%1$s","wed":"%1$s","thu":"%1$s","fri":"%1$s","sat":"%1$s","sun":"%1$s"}', m)
$$;
create function pg_temp.plan() returns jsonb language sql as $$
  select ('{"sections":[{"id":"s1","name":"Changing room","subsections":['
    || '{"id":"g1","name":"Showers","brief_area_id":null,"areas":['
    || '{"id":"r1","name":"Shower drains","days":' || pg_temp.alldays('scrub') || '},'
    || '{"id":"r2","name":"Cubicle walls","days":' || pg_temp.alldays('wash') || '}]},'
    || '{"id":"g2","name":"Lockers","brief_area_id":null,"areas":['
    || '{"id":"r3","name":"Locker tops","days":' || pg_temp.alldays('clean') || '}]}]}]}')::jsonb
$$;
create function pg_temp.book() returns jsonb language plpgsql as $$
declare
  admin_u uuid := tests.mk_user('admin'); buyer_u uuid := tests.mk_user('buyer'); vendor_u uuid := tests.mk_user('vendor'); crew_u uuid := tests.mk_user('crew');
  duly_org uuid; vend uuid; buyer_org uuid; site uuid; brief uuid; quote uuid; job uuid;
begin
  select id into duly_org from public.organisations where kind = 'platform';
  select id into vend from public.organisations where name = 'Clean-Fit';
  insert into public.memberships values (duly_org, admin_u, 'platform_admin'), (vend, vendor_u, 'vendor_admin'), (vend, crew_u, 'operative');
  insert into public.vendor_profiles (org_id, hourly_rate, base_lat, base_lng) values (vend, 20, 51.89, 0.90) on conflict (org_id) do update set hourly_rate = 20;
  perform tests.as_user(admin_u); update public.organisations set verification_tier = 3 where id = vend;
  perform tests.as_user(buyer_u); buyer_org := public.create_buyer_org('Gym Ltd', 'sme');
  insert into public.sites (org_id, name, town, postcode, lat, lng, geofence_m) values (buyer_org, 'Gym', 'Colchester', 'CO1 1AA', 51.8892, 0.9042, 150) returning id into site;
  insert into public.briefs (buyer_org_id, site_id, title) values (buyer_org, site, 'Gym clean') returning id into brief;
  insert into public.brief_versions (brief_id, version, visits_per_week, schedule) values (brief, 1, 1,
    '[{"name":"Showers","areas":[{"id":"a1","name":"Showers","minutes":60,"standards":[{"id":"s1","text":"Drains clear"}]}]}]'::jsonb);
  update public.brief_versions set locked_at = now(), locked_by = auth.uid() where brief_id = brief and version = 1;
  insert into public.quotes (brief_id, brief_version, vendor_org_id) values (brief, 1, vend) returning id into quote;
  perform tests.as_user(vendor_u);
  insert into public.work_schedules (quote_id, legend, plan) values (quote, pg_temp.legend(), pg_temp.plan());
  update public.work_schedules set status = 'submitted' where quote_id = quote;
  perform public.submit_quote(quote);
  perform tests.as_user(buyer_u); job := public.accept_quote(quote, now() + interval '1 day');
  perform tests.as_user(vendor_u); insert into public.job_assignments (job_id, user_id, role) values (job, crew_u, 'lead');
  perform tests.as_su();
  return jsonb_build_object('crew', crew_u, 'job', job);
end $$;

do $$
declare f jsonb; job uuid; crew uuid; n int; added text;
begin
  f := pg_temp.book(); job := (f ->> 'job')::uuid; crew := (f ->> 'crew')::uuid;
  perform tests.as_user(crew);
  perform tests.throws(format('select public.end_work(%L)', job), '%Start work before%', 'work cannot be ended before it is started');
  perform public.check_in(job, 51.8893, 0.9043);
  perform tests.throws(format('select public.end_work(%L)', job), '%Say why%', 'leaving areas needs a reason');
  -- Nothing ticked can still be ended, with a reason: everything is recorded as skipped (rolled back here so the test can go on).
  begin
    perform public.end_work(job, 'not_accessible');
    perform tests.eq((select count(*)::int from public.visit_area_edits where job_id = job and kind = 'skip' and reason_code = 'not_accessible'), 3, 'a visit with nothing done ends with every area skipped');
    raise exception 'undo';
  exception when others then
    if sqlerrm <> 'undo' then raise; end if;
  end;

  insert into public.plan_results (job_id, plan_item_id, done) values (job, 'r1', true);
  perform tests.throws(format('select public.end_work(%L)', job), '%Say why%', 'leaving areas needs a reason');
  perform tests.throws(format('select public.end_work(%L, %L)', job, 'other'), '%Say why%', '"other" needs words');
  -- r1 is ticked but g1 has no after photo: the plain finish still refuses, ending work does not.
  perform tests.throws(format('select public.complete_job(%L)', job), '%after photo%', 'the plain finish still needs the after photo');
  perform public.edit_visit_area(p_job => job, p_kind => 'add', p_name => 'Check mirrors', p_group => 'g1');
  n := public.end_work(job, 'next_visit');
  perform tests.eq(n, 3, 'r2, r3 and the added area were left');
  perform tests.eq((select status from public.jobs where id = job), 'completed', 'the visit is completed without the after photo');
  perform tests.eq((select count(*)::int from public.visit_area_edits where job_id = job and kind = 'skip' and reason_code = 'next_visit'), 2, 'the planned areas left are skipped with the reason');
  perform tests.eq((select count(*)::int from public.visit_area_edits where job_id = job and kind = 'add'), 0, 'an added area left undone is dropped');
  perform tests.ok((select data -> 'parts_without_after_photo' ? 'g1' from public.job_events where job_id = job and kind = 'check_out'), 'the check-out names the part with no after photo');
end $$;
