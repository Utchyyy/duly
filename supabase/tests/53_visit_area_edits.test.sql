-- The crew change the day's checklist for one visit: skip with a reason, reword, add; the schedule itself stays as locked.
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


create function pg_temp.rows_n(p_job uuid, p_who uuid) returns int language plpgsql as $f$
declare n int; begin perform tests.as_su(); select count(*)::int into n from private.job_planned_rows(p_job); perform tests.as_user(p_who); return n; end $f$;
create function pg_temp.row_val(p_job uuid, p_item text, p_col text, p_who uuid) returns text language plpgsql as $f$
declare v text; begin perform tests.as_su();
  select case p_col when 'name' then item_name else group_id end into v from private.job_planned_rows(p_job) where item_id = p_item;
  perform tests.as_user(p_who); return v; end $f$;

do $$
declare iss uuid; f jsonb; f2 jsonb; job uuid; crew uuid; buyer uuid; vend uuid; ex text; n int; added text;
begin
  f := pg_temp.book_with_plan(); job := (f ->> 'job')::uuid; crew := (f ->> 'crew')::uuid; buyer := (f ->> 'buyer')::uuid;
  perform tests.as_user(crew);
  perform tests.throws(format('select public.edit_visit_area(%L, %L, %L, null, %L)', job, 'skip', 'r1', 'x'), '%in progress%', 'nothing can be changed before check-in');
  perform public.check_in(job, 51.8893, 0.9043);

  -- skip needs a reason; the schedule is untouched
  perform tests.throws(format('select public.edit_visit_area(%L, %L, %L)', job, 'skip', 'r1'), '%Say why%', 'a skip needs a reason');
  perform public.edit_visit_area(p_job => job, p_kind => 'skip', p_item => 'r1', p_code => 'other', p_reason => 'Shower out of order');
  perform tests.eq(pg_temp.rows_n(job, crew), 2, 'a skipped area leaves the checklist');
  perform tests.throws(format('insert into public.plan_results (job_id, plan_item_id, done) values (%L, %L, true)', job, 'r1'), '%not planned for this visit%', 'a skipped area cannot be ticked');
  perform tests.ok((select (ws.plan -> 'sections' -> 0 -> 'subsections' -> 0 -> 'areas' -> 0 ->> 'name') = 'Shower drains' from public.work_schedules ws join public.jobs j on j.quote_id = ws.quote_id where j.id = job), 'the locked schedule is unchanged');
  perform tests.eq(public.job_check_mode(job), 'plan', 'the visit stays on the schedule check');

  -- reword
  perform public.edit_visit_area(job, 'rename', 'r2', 'Cubicle walls and doors');
  perform tests.eq(pg_temp.row_val(job, 'r2', 'name', crew), 'Cubicle walls and doors', 'a reworded area shows the new words');

  -- add
  perform tests.throws(format('select public.edit_visit_area(%L, %L, null, %L, null, %L)', job, 'add', 'Mop foyer', 'nope'), '%Choose a part%', 'an added area must belong to one of the day''s parts');
  perform public.edit_visit_area(job, 'add', null, 'Mop foyer', 'Spill reported', 'g2');
  select e.item_id into added from public.visit_area_edits e where e.job_id = job and e.kind = 'add';
  perform tests.eq(pg_temp.row_val(job, added, 'group', crew), 'g2', 'an added area sits in the part chosen');
  perform tests.eq(pg_temp.rows_n(job, crew), 3, 'two scheduled plus one added');

  -- the last area cannot be skipped
  perform public.edit_visit_area(p_job => job, p_kind => 'skip', p_item => 'r3', p_code => 'not_accessible');
  -- the last area cannot be skipped (a visit planning one area)
  f2 := pg_temp.book_with_plan(null, ('{"sections":[{"id":"s1","name":"A","subsections":[{"id":"g1","name":"B","brief_area_id":null,"areas":[{"id":"r1","name":"Only","days":' || pg_temp.alldays('clean') || '}]}]}]}')::jsonb);
  perform tests.as_user((f2 ->> 'crew')::uuid); perform public.check_in((f2 ->> 'job')::uuid, 51.8893, 0.9043);
  perform tests.throws(format('select public.edit_visit_area(p_job => %L, p_kind => %L, p_item => %L, p_code => %L)', f2 ->> 'job', 'skip', 'r1', 'not_needed'), '%At least one area%', 'one area must stay');
  perform tests.as_user(crew);
  -- undo
  perform public.edit_visit_area(job, 'undo', 'r3');
  perform tests.eq(pg_temp.rows_n(job, crew), 3, 'undoing a skip puts the area back');

  -- ticked areas cannot be skipped; finishing follows the edited list
  insert into public.plan_results (job_id, plan_item_id, done) values (job, 'r3', true);
  perform tests.throws(format('select public.edit_visit_area(p_job => %L, p_kind => %L, p_item => %L, p_code => %L)', job, 'skip', 'r3', 'not_needed'), '%Untick%', 'a ticked area must be unticked before skipping');
  insert into public.plan_results (job_id, plan_item_id, done) values (job, 'r2', true), (job, added, true);
  insert into public.evidence (job_id, area_id, kind, storage_path, lat, lng) values
    (job, 'g1', 'photo_after', job || '/g1/1.jpg', 51.8893, 0.9043), (job, 'g2', 'photo_after', job || '/g2/1.jpg', 51.8893, 0.9043);
  perform public.complete_job(job, 51.8893, 0.9043);
  perform tests.as_su();
  perform tests.eq((select status::text from public.jobs where id = job), 'completed', 'the visit completes on the edited checklist');

  -- after completion nobody can edit; the client sees the edits; they are audited
  perform tests.as_user(crew);
  perform tests.throws(format('select public.edit_visit_area(%L, %L, %L, %L)', job, 'rename', 'r2', 'late'), '%in progress%', 'a finished visit cannot be changed');
  perform tests.as_user(buyer);
  perform tests.eq((select count(*)::int from public.visit_area_edits where job_id = job), 3, 'the client can read the changes');
  perform tests.throws(format('insert into public.visit_area_edits (job_id, kind, item_id, name, group_id) values (%L, %L, %L, %L, %L)', job, 'add', 'x1', 'n', 'g1'), '%row-level security%', 'nobody writes the table directly');
  -- a complaint can name an area added on the day, but it cannot become a rework visit
  insert into public.issues (job_id, kind, description, plan_item_id) values (job, 'quality', 'Foyer not mopped', added) returning id into iss;
  perform tests.ok((select plan_label like '%Mop foyer' from public.issues where id = iss), 'the complaint is labelled with the added area');
  perform tests.as_user((f ->> 'vendor')::uuid);
  perform tests.throws(format('select public.book_rework(%L, now() + interval ''2 days'')', iss), '%added on the day%', 'an added area cannot be redone as a rework visit');
  perform tests.as_user(tests.mk_user('stranger2'));
  perform tests.eq((select count(*)::int from public.visit_area_edits where job_id = job), 0, 'a stranger sees nothing');
  perform tests.as_su();
  perform tests.ok(exists (select 1 from public.audit_log where job_id = job and table_name = 'visit_area_edits'), 'changes are in the audit trail');
end $$;
