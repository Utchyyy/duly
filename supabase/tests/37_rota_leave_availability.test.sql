-- Leave and weekly availability on the rota: who may set them, and what they do to the rota and to visits.
create function pg_temp.email_of(u uuid) returns text language sql security definer as $$ select email::text from auth.users where id = u $$;

do $$
declare
  f jsonb; vend uuid; vendor_u uuid; owner uuid; crew uuid; contract uuid; job uuid; site uuid;
  crew2 uuid := tests.mk_user('lv-crew2'); outsider uuid := tests.mk_user('lv-outsider');
  wd text; other text; vis uuid[]; first_visit uuid; first_date date; second_visit uuid; second_date date; n integer; lv uuid; lv2 uuid; r record; rows jsonb;
  crew_before bigint; recreated uuid;
begin
  f := tests.book_job('enterprise', array['mon','tue','wed','thu','fri','sat','sun'], '09:00');
  vend := (f ->> 'vendor_org')::uuid; vendor_u := (f ->> 'vendor')::uuid; owner := (f ->> 'buyer')::uuid; crew := (f ->> 'crew')::uuid;
  contract := (f ->> 'contract')::uuid; job := (f ->> 'job')::uuid; site := (f ->> 'site')::uuid;
  insert into public.memberships values (vend, crew2, 'operative');
  update public.sites set name = 'Leave Test Site' where id = site;
  select private.job_weekday(job) into wd; select d into other from unnest(array['mon','tue','wed','thu','fri','sat','sun']) d where d <> wd limit 1;
  perform tests.as_user(vendor_u);
  perform public.schedule_visits(contract, 2);
  perform public.set_rota_slot(contract, crew2, wd, 'crew');
  perform tests.as_su();
  select array_agg(id order by scheduled_start) into vis from public.jobs where contract_id = contract and private.job_weekday(id) = wd and scheduled_start > now();
  perform tests.ok(cardinality(vis) >= 2, 'there are at least two upcoming visits on the rota weekday');
  perform tests.eq((select count(*) from public.job_assignments where user_id = crew2 and job_id = any (vis)), cardinality(vis)::bigint, 'the rota put the cleaner on all of them');

  -- Weekly availability.
  perform tests.as_user(vendor_u);
  perform tests.throws(format('select public.set_unavailable_days(%L, %L, array[%L])', vend, crew2, wd), '%Take that cleaner off the rota%', 'a weekday cannot be marked unavailable over a rota slot');
  perform tests.throws(format('select public.set_unavailable_days(%L, %L, array[''funday''])', vend, crew2), '%Weekday%', 'the weekday must be real');
  perform tests.throws(format('select public.set_unavailable_days(%L, %L, array[%L])', vend, owner, other), '%not a cleaner in your team%', 'only the vendor''s own cleaners');
  perform public.set_unavailable_days(vend, crew2, array[other]);
  perform tests.eq((select count(*) from public.crew_unavailable_days where user_id = crew2), 1::bigint, 'an unavailable weekday is saved');
  perform tests.throws(format('select public.set_rota_slot(%L, %L, %L)', contract, crew2, other), '%not available on that weekday%', 'the rota will not put them on it');
  rows := jsonb_build_array(jsonb_build_object('line', 2, 'site', 'Leave Test Site', 'weekday', other, 'email', pg_temp.email_of(crew2)));
  select * into r from public.import_rota(vend, rows, true);
  perform tests.ok(not r.ok and r.message like '%not available on%', 'nor will an import row for it, which says why');
  perform public.set_unavailable_days(vend, crew2, '{}');
  perform tests.eq((select count(*) from public.crew_unavailable_days where user_id = crew2), 0::bigint, 'the list can be cleared');
  perform tests.ok((select ok from public.import_rota(vend, rows, true)), 'and then the same import row passes');

  -- Who may set leave.
  perform tests.as_su(); first_visit := vis[1]; second_visit := vis[2];
  first_date := private.job_local_date(first_visit); second_date := private.job_local_date(second_visit);
  select count(*) into crew_before from public.job_assignments where user_id = crew and job_id = first_visit;
  perform tests.as_user(crew);
  perform tests.throws(format('select public.add_crew_leave(%L, %L, %L, %L)', vend, crew2, first_date, first_date), '%Not allowed%', 'crew cannot set leave');
  perform tests.as_user(owner);
  perform tests.throws(format('select public.add_crew_leave(%L, %L, %L, %L)', vend, crew2, first_date, first_date), '%Not allowed%', 'nor the Enterprise');
  perform tests.as_user(outsider);
  perform tests.throws(format('select public.add_crew_leave(%L, %L, %L, %L)', vend, crew2, first_date, first_date), '%Not allowed%', 'nor a stranger');
  perform tests.as_user(vendor_u);
  perform tests.throws(format('select public.add_crew_leave(%L, %L, %L, %L)', vend, crew2, first_date, first_date - 1), '%cannot be before%', 'the last day cannot be before the first');
  perform tests.throws(format('select public.add_crew_leave(%L, %L, %L, %L)', vend, crew2, first_date, first_date + 400), '%at most a year%', 'leave is at most a year');
  perform tests.throws(format('select public.add_crew_leave(%L, %L, %L, %L)', vend, owner, first_date, first_date), '%not a cleaner in your team%', 'only the vendor''s own cleaners');

  -- Leave takes them off visits that have not started.
  n := public.add_crew_leave(vend, crew2, first_date, first_date, 'holiday');
  perform tests.eq(n, 1, 'leave for one day takes the cleaner off that one visit and says so');
  perform tests.as_su();
  perform tests.eq((select count(*) from public.job_assignments where user_id = crew2 and job_id = first_visit), 0::bigint, 'they are off the visit');
  perform tests.eq((select count(*) from public.job_assignments where user_id = crew2 and job_id = second_visit), 1::bigint, 'and still on the next one');
  perform tests.eq((select count(*) from public.job_assignments where user_id = crew and job_id = first_visit), crew_before, 'another cleaner on that visit is untouched');
  -- A visit that is under way is never touched.
  update public.jobs set status = 'on_site' where id = second_visit;
  perform tests.as_user(vendor_u);
  n := public.add_crew_leave(vend, crew2, second_date, second_date);
  perform tests.eq(n, 0, 'leave over a visit already under way changes nothing');
  perform tests.as_su();
  perform tests.eq((select count(*) from public.job_assignments where user_id = crew2 and job_id = second_visit), 1::bigint, 'the cleaner stays on it');
  select id into lv from public.crew_leave where user_id = crew2 and starts_on = first_date; select id into lv2 from public.crew_leave where user_id = crew2 and starts_on = second_date;

  -- A new visit in the leave is not given to the cleaner on leave.
  delete from public.jobs where id = first_visit;
  perform tests.as_user(vendor_u);
  perform public.schedule_visits(contract, 2);
  perform tests.as_su();
  select id into recreated from public.jobs where contract_id = contract and private.job_local_date(id) = first_date and status <> 'cancelled';
  perform tests.ok(recreated is not null and recreated <> first_visit, 'the visit on the leave day was booked again');
  perform tests.eq((select count(*) from public.job_assignments where user_id = crew2 and job_id = recreated), 0::bigint, 'and the rota did not give it to the cleaner on leave');

  -- Reading.
  perform tests.as_user(crew2); perform tests.eq((select count(*) from public.crew_leave), 2::bigint, 'a cleaner reads their own leave');
  perform tests.as_user(crew); perform tests.eq((select count(*) from public.crew_leave), 0::bigint, 'not another cleaner''s');
  perform tests.as_user(owner); perform tests.eq((select count(*) from public.crew_leave) + (select count(*) from public.crew_unavailable_days), 0::bigint, 'the Enterprise reads none');
  perform tests.as_user(vendor_u); perform tests.eq((select count(*) from public.crew_leave), 2::bigint, 'the vendor reads all');

  -- Ending leave, and the rota covering the day again.
  perform tests.as_user(crew);
  perform tests.throws(format('select public.remove_crew_leave(%L)', lv), '%Not allowed%', 'crew cannot remove leave');
  perform tests.as_user(vendor_u);
  perform public.remove_crew_leave(lv);
  perform tests.eq((select count(*) from public.crew_leave where id = lv), 0::bigint, 'leave can be removed');
  perform public.set_rota_slot(contract, crew2, wd, 'crew');
  perform tests.as_su();
  perform tests.eq((select count(*) from public.job_assignments where user_id = crew2 and job_id = recreated), 1::bigint, 'and the rota gives the cleaner that day''s visit again');
  perform tests.ok(exists (select 1 from public.audit_log where table_name = 'crew_leave' and op = 'INSERT'), 'leave is in the audit trail');
end $$;
