-- The day report: assumed hours from start to finish, shared across the areas by the vendor's own minutes, with an ergonomic balance.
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
declare f jsonb; job uuid; crew uuid; rep jsonb; s numeric;
begin
  f := pg_temp.book(); job := (f ->> 'job')::uuid; crew := (f ->> 'crew')::uuid;
  perform tests.as_user(crew);
  perform public.check_in(job, 51.8893, 0.9043);
  insert into public.plan_results (job_id, plan_item_id, done) values (job, 'r1', true), (job, 'r2', true), (job, 'r3', true);
  perform tests.as_su();
  -- Checked in two hours before the last thing recorded.
  update public.job_events set at = now() - interval '120 minutes' where job_id = job and kind = 'check_in';
  perform tests.as_user(crew);
  rep := public.visit_day_report(job);

  perform tests.ok(not (rep ? 'active_minutes') and not (rep ? 'idle_minutes') and not (rep ? 'gaps'), 'the report no longer carries "active" or "idle" time');
  perform tests.eq((rep ->> 'assumed_work_minutes')::int, 120, 'assumed work hours run from start to finish');
  perform tests.eq(rep ->> 'start_basis', 'check_in', 'the start is the check-in');
  select sum((p ->> 'assumed_minutes')::numeric) into s from jsonb_array_elements(rep -> 'parts') p;
  perform tests.ok(abs(s - 120) <= 2, 'the parts share the whole time between them');
  perform tests.eq((select (p ->> 'assumed_minutes')::int from jsonb_array_elements(rep -> 'parts') p where p ->> 'group_id' = 'g1'), 101, 'the share follows the vendor minutes (scrub 10 + wash 6 of 19)');
  perform tests.eq(jsonb_array_length(rep -> 'balance' -> 'by_method'), 3, 'assumed time is shown for each method used');
  perform tests.eq(rep -> 'balance' -> 'by_method' -> 0 ->> 'method', 'scrub', 'the method with the most assumed time comes first');
  perform tests.eq(rep -> 'balance' -> 'longest_run' ->> 'method', 'scrub', 'the longest run on one method is named');

  -- Checked in the evening before: the start is the first thing recorded, not the check-in.
  perform tests.as_su();
  update public.job_events set at = now() - interval '20 hours' where job_id = job and kind = 'check_in';
  perform tests.as_user(crew);
  rep := public.visit_day_report(job);
  perform tests.eq(rep ->> 'start_basis', 'first_activity', 'a check-in long before any work is not counted as work');
  perform tests.ok((rep ->> 'assumed_work_minutes')::int <= 1, 'so the assumed hours stay with the recorded work');
end $$;
