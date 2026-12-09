-- A contract's crew size: who sets it, what the rota shows against it, and the dispatch board's short-crew flag.

do $$
declare
  f jsonb; vend uuid; owner uuid; vendor_u uuid; crew uuid; contract uuid; job uuid; site uuid;
  outsider uuid := tests.mk_user('cs-outsider'); crew2 uuid := tests.mk_user('cs-crew2'); wd text; r record; n integer;
begin
  f := tests.book_job('enterprise', array['mon','tue','wed','thu','fri','sat','sun'], '09:00');
  vend := (f ->> 'vendor_org')::uuid; owner := (f ->> 'buyer')::uuid; vendor_u := (f ->> 'vendor')::uuid;
  crew := (f ->> 'crew')::uuid; contract := (f ->> 'contract')::uuid; job := (f ->> 'job')::uuid; site := (f ->> 'site')::uuid;
  insert into public.memberships values (vend, crew2, 'operative');
  update public.sites set name = 'Crew Size Test Site' where id = site;
  select private.job_weekday(job) into wd;
  perform tests.eq((select crew_size from public.contracts where id = contract)::integer, 1, 'a contract starts with a crew of one');

  -- Who may set it.
  perform tests.as_user(outsider);
  perform tests.throws(format('select public.set_contract_crew_size(%L, 2)', contract), '%Not allowed%', 'a stranger cannot');
  perform tests.as_user(owner);
  perform tests.throws(format('select public.set_contract_crew_size(%L, 2)', contract), '%Not allowed%', 'nor can the Enterprise');
  perform tests.as_user(crew);
  perform tests.throws(format('select public.set_contract_crew_size(%L, 2)', contract), '%Not allowed%', 'nor crew');
  perform tests.as_user(vendor_u);
  perform tests.throws(format('select public.set_contract_crew_size(%L, 0)', contract), '%1 to 20%', 'a crew of none is refused');
  perform tests.throws(format('select public.set_contract_crew_size(%L, 21)', contract), '%1 to 20%', 'and one of 21');
  perform public.set_contract_crew_size(contract, 2);
  perform tests.eq((select crew_size from public.contracts where id = contract)::integer, 2, 'the vendor sets it');

  -- Rota coverage.
  perform tests.eq((select count(*)::int from public.rota_coverage(vend) where contract_id = contract), 7, 'coverage lists each weekday the contract is worked');
  perform tests.eq((select max(needed) from public.rota_coverage(vend) where contract_id = contract), 2, 'against the crew size');
  perform tests.eq((select sum(assigned)::int from public.rota_coverage(vend) where contract_id = contract), 0, 'with nobody on the rota yet');
  perform public.set_rota_slot(contract, crew, wd);
  perform tests.eq((select assigned from public.rota_coverage(vend) where contract_id = contract and weekday = wd), 1, 'one cleaner on a day is one of two');
  perform public.set_rota_slot(contract, crew2, wd);
  perform tests.eq((select assigned from public.rota_coverage(vend) where contract_id = contract and weekday = wd), 2, 'two is full');
  perform tests.as_user(outsider);
  perform tests.throws(format('select * from public.rota_coverage(%L)', vend), '%Not allowed%', 'a stranger cannot read the rota coverage');
  perform tests.as_user(crew);
  perform tests.throws(format('select * from public.rota_coverage(%L)', vend), '%Not allowed%', 'nor can crew');

  -- The dispatch board.
  perform tests.as_su();
  delete from public.job_assignments where job_id = job;
  insert into public.job_assignments (job_id, user_id, role) values (job, crew, 'lead');
  perform tests.as_user(vendor_u);
  select * into r from public.dispatch_board(vend, current_date - 1, current_date + 3) where job_id = job;
  perform tests.eq(r.attention, 'short_crew', 'a visit with one cleaner on a crew of two is short');
  perform tests.as_su();
  insert into public.job_assignments (job_id, user_id, role) values (job, crew2, 'crew');
  perform tests.as_user(vendor_u);
  select * into r from public.dispatch_board(vend, current_date - 1, current_date + 3) where job_id = job;
  perform tests.ok(r.attention is distinct from 'short_crew', 'with the second cleaner it is not');
  perform tests.as_su();
  delete from public.job_assignments where job_id = job;
  perform tests.as_user(vendor_u);
  select * into r from public.dispatch_board(vend, current_date - 1, current_date + 3) where job_id = job;
  perform tests.eq(r.attention, 'no_crew', 'a visit with nobody is still no crew, not short');
end $$;
