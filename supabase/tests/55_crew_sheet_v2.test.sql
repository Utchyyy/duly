-- Crew sheet round two: method change, skip reason codes, the end-of-day report, and the photo retention hold.
create function pg_temp.legend() returns jsonb language sql as $$
  select '{"scrub":{"label":"Scrub","minutes":10},"wash":{"label":"Wash","minutes":6},"clean":{"label":"Clean","minutes":3},"mop":{"label":"Mop","minutes":5}}'::jsonb
$$;
create function pg_temp.alldays(m text) returns text language sql as $$
  select format('{"mon":"%1$s","tue":"%1$s","wed":"%1$s","thu":"%1$s","fri":"%1$s","sat":"%1$s","sun":"%1$s"}', m)
$$;
-- Every row is planned on every weekday except r4 (never planned), so the visit day does not matter.
create function pg_temp.plan() returns jsonb language sql as $$
  select ('{"sections":[{"id":"s1","name":"Changing room","subsections":['
    || '{"id":"g1","name":"Showers","brief_area_id":null,"areas":['
    || '{"id":"r1","name":"Shower drains","days":' || pg_temp.alldays('scrub') || '},'
    || '{"id":"r2","name":"Cubicle walls","days":' || pg_temp.alldays('wash') || '},'
    || '{"id":"r4","name":"Spare room","days":{}}]},'
    || '{"id":"g2","name":"Lockers","brief_area_id":null,"areas":['
    || '{"id":"r3","name":"Locker tops","days":' || pg_temp.alldays('clean') || '}]}]}]}')::jsonb
$$;

-- Books a job with a locked schedule: the vendor sends it, the client accepts, the vendor assigns the crew.
create function pg_temp.book_with_plan(p_start timestamptz default null, p_plan jsonb default null) returns jsonb language plpgsql as $$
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
  insert into public.work_schedules (quote_id, legend, plan) values (quote, pg_temp.legend(), coalesce(p_plan, pg_temp.plan()));
  update public.work_schedules set status = 'submitted' where quote_id = quote;
  perform public.submit_quote(quote);
  perform tests.as_user(buyer_u); job := public.accept_quote(quote, now() + interval '1 day');
  perform tests.as_user(vendor_u); insert into public.job_assignments (job_id, user_id, role) values (job, crew_u, 'lead');
  perform tests.as_su();
  if p_start is not null then update public.jobs set scheduled_start = p_start, scheduled_end = p_start + interval '90 minutes' where id = job; end if;
  return jsonb_build_object('admin', admin_u, 'buyer', buyer_u, 'vendor', vendor_u, 'crew', crew_u, 'job', job, 'brief', brief);
end $$;



do $$
declare f jsonb; job uuid; crew uuid; buyer uuid; vendor uuid; rep jsonb; n int; added text;
begin
  f := pg_temp.book_with_plan(); job := (f ->> 'job')::uuid; crew := (f ->> 'crew')::uuid; buyer := (f ->> 'buyer')::uuid; vendor := (f ->> 'vendor')::uuid;
  perform tests.as_user(crew);
  perform public.check_in(job, 51.8893, 0.9043);

  -- method change
  perform tests.throws(format('select public.edit_visit_area(%L, %L, %L, null, null, null, %L)', job, 'method', 'r1', 'polish'), '%Choose scrub%', 'an unknown method is refused');
  perform public.edit_visit_area(p_job => job, p_kind => 'method', p_item => 'r1', p_method => 'hoover');
  perform tests.eq((select method from public.visit_area_edits where job_id = job and item_id = 'r1'), 'hoover', 'the crew can change the method for the day');
  perform public.edit_visit_area(p_job => job, p_kind => 'rename', p_item => 'r1', p_name => 'Shower drains and grilles');
  perform tests.ok((select method = 'hoover' and name = 'Shower drains and grilles' from public.visit_area_edits where job_id = job and item_id = 'r1'), 'rewording keeps the method change');

  -- skip reason codes
  perform tests.throws(format('select public.edit_visit_area(%L, %L, %L)', job, 'skip', 'r2'), '%Say why%', 'a skip needs a reason code');
  perform tests.throws(format('select public.edit_visit_area(p_job => %L, p_kind => %L, p_item => %L, p_code => %L)', job, 'skip', 'r2', 'other'), '%Say why%', '"other" needs the crew''s own words');
  perform tests.throws(format('select public.edit_visit_area(p_job => %L, p_kind => %L, p_item => %L, p_code => %L)', job, 'skip', 'r2', 'bored'), '%Unknown reason%', 'an unknown code is refused');
  perform public.edit_visit_area(p_job => job, p_kind => 'skip', p_item => 'r2', p_code => 'next_visit');
  perform tests.ok((select reason_code = 'next_visit' and reason = 'Left for the next visit' from public.visit_area_edits where job_id = job and item_id = 'r2'), 'a code alone stores its plain-words label');
  perform tests.throws(format('select public.edit_visit_area(p_job => %L, p_kind => %L, p_item => %L, p_method => %L)', job, 'method', 'r2', 'clean'), '%Put this area back%', 'a skipped area has no method to change');

  -- add with a method; tick, photo, then the report
  perform public.edit_visit_area(p_job => job, p_kind => 'add', p_name => 'Mop foyer', p_group => 'g2', p_method => 'mop');
  select item_id into added from public.visit_area_edits where job_id = job and kind = 'add';
  insert into public.plan_results (job_id, plan_item_id, done) values (job, 'r1', true), (job, 'r3', true), (job, added, true);
  insert into public.evidence (job_id, area_id, kind, storage_path, lat, lng) values (job, 'g1', 'photo_before', job || '/g1/b.jpg', 51.8893, 0.9043), (job, 'g1', 'photo_after', job || '/g1/a.jpg', 51.8893, 0.9043);
  rep := public.visit_day_report(job);
  perform tests.eq((rep -> 'totals' ->> 'tasks_done')::int, 3, 'the report counts the tasks done');
  perform tests.eq((rep -> 'totals' ->> 'skipped')::int, 1, 'and the one skipped');
  perform tests.eq((rep -> 'totals' ->> 'method_changes')::int, 1, 'and the method change');
  perform tests.eq((rep -> 'totals' ->> 'photos_after')::int, 1, 'and the after photos');
  perform tests.eq(jsonb_array_length(rep -> 'parts'), 2, 'two parts are in the report');
  perform tests.ok((select (p ->> 'complete')::boolean from jsonb_array_elements(rep -> 'parts') p where p ->> 'group_id' = 'g1'), 'a part with every task ticked and an after photo is complete');
  perform tests.ok((select (p ->> 'needs_photo')::boolean from jsonb_array_elements(rep -> 'parts') p where p ->> 'group_id' = 'g2'), 'a part ticked with no after photo needs one');
  perform tests.ok(exists (select 1 from jsonb_array_elements(rep -> 'flags') x where x ->> 'code' = 'needs_photo'), 'and the report says so');
  perform tests.ok(exists (select 1 from jsonb_array_elements(rep -> 'flags') x where x ->> 'code' = 'carry_forward'), 'a skip left for the next visit is flagged for planning');
  perform tests.eq(rep -> 'method_changes' -> 0 ->> 'to', 'hoover', 'the method change is listed');
  perform tests.ok(not (rep::text ~* 'hourly|pay|price'), 'the report carries no pay or price');

  -- who may read it
  perform tests.as_user(buyer);
  perform tests.throws(format('select public.visit_day_report(%L)', job), '%Job not found%', 'the client does not get the working report');
  perform tests.as_user(vendor);
  perform tests.ok(public.visit_day_report(job) is not null, 'the vendor''s staff do');
  perform tests.as_user(tests.mk_user('stranger3'));
  perform tests.throws(format('select public.visit_day_report(%L)', job), '%Job not found%', 'a stranger does not');

  -- retention hold
  perform tests.as_su();
  update public.data_retention_rules set enabled = true, months = 1 where key = 'evidence_photos';
  update public.evidence set taken_at = now() - interval '2 months' where job_id = job;
  select count(*) into n from private.storage_due(10000) d join public.evidence e on e.id = d.id where d.kind = 'photo' and e.job_id = job;
  perform tests.eq(n, 2, 'with the photo rule on, old photos are due for removal');
  update public.jobs set status = 'disputed' where id = job;
  select count(*) into n from private.storage_due(10000) d join public.evidence e on e.id = d.id where d.kind = 'photo' and e.job_id = job;
  perform tests.eq(n, 0, 'but not those of a disputed job');
  update public.jobs set status = 'in_progress' where id = job;
  update public.data_retention_rules set enabled = false where key = 'evidence_photos';
end $$;
