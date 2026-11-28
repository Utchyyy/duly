-- Rolling visits, the standing rota, and the rota import.
create function pg_temp.email_of(u uuid) returns text language sql security definer as $$ select email::text from auth.users where id = u $$;

do $$
declare
  f jsonb; ent uuid; vend uuid; owner uuid; vendor_u uuid; crew uuid; contract uuid; job uuid; site uuid;
  outsider uuid := tests.mk_user('rr-outsider'); crew2 uuid := tests.mk_user('rr-crew2'); wd text; other_wd text;
  slot uuid; n integer; before_n bigint; rows jsonb; r record;
begin
  f := tests.book_job('enterprise', array['mon','tue','wed','thu','fri','sat','sun'], '09:00');
  ent := (f ->> 'buyer_org')::uuid; vend := (f ->> 'vendor_org')::uuid; owner := (f ->> 'buyer')::uuid; vendor_u := (f ->> 'vendor')::uuid;
  crew := (f ->> 'crew')::uuid; contract := (f ->> 'contract')::uuid; job := (f ->> 'job')::uuid; site := (f ->> 'site')::uuid;
  insert into public.memberships values (vend, crew2, 'operative');
  -- The suite shares one vendor, so give this site a name no other test's contract has.
  update public.sites set name = 'Rota Test Site' where id = site;
  select private.job_weekday(job) into wd; select d into other_wd from unnest(array['mon','tue','wed','thu','fri','sat','sun']) d where d <> wd limit 1;

  -- Rolling is off until someone switches it on.
  select count(*) into before_n from public.jobs where contract_id = contract;
  perform private.roll_visits();
  perform tests.eq((select count(*) from public.jobs where contract_id = contract), before_n, 'a contract with rolling off books nothing by itself');
  perform tests.eq((select roll_ahead_weeks from public.contracts where id = contract)::integer, 0, 'rolling is off by default');

  -- Who may switch it on.
  perform tests.as_user(outsider);
  perform tests.throws(format('select public.set_contract_rolling(%L, 2)', contract), '%Not allowed%', 'a stranger cannot');
  perform tests.as_user(crew);
  perform tests.throws(format('select public.set_contract_rolling(%L, 2)', contract), '%Not allowed%', 'nor can crew');
  perform tests.as_user(vendor_u);
  perform tests.throws(format('select public.set_contract_rolling(%L, 13)', contract), '%0 to 12%', 'more than 12 weeks is refused');
  n := public.set_contract_rolling(contract, 2);
  perform tests.ok(n >= 13, 'switching on books the next two weeks straight away (every day is a visit day)');
  perform tests.as_su();
  perform tests.eq((select count(*) from public.jobs where contract_id = contract and status = 'matched' and scheduled_start::date <= current_date + 14), (select count(*) from public.jobs where contract_id = contract and status = 'matched'), 'and no further than two weeks ahead');
  select count(*) into before_n from public.jobs where contract_id = contract;
  perform tests.eq(private.roll_visits(), 0, 'the daily scan finds nothing to add: already booked');
  perform tests.eq((select count(*) from public.jobs where contract_id = contract), before_n, 'so it never duplicates a visit');

  -- The end date is respected.
  delete from public.jobs where contract_id = contract and id <> job;
  update public.contracts set ends_on = current_date + 2 where id = contract;
  perform private.roll_visits();
  perform tests.eq((select count(*) from public.jobs where contract_id = contract and scheduled_start::date > current_date + 3), 0::bigint, 'a visit is never booked past the contract''s end date');
  perform tests.ok((select count(*) from public.jobs where contract_id = contract) > 1, 'but those before it are');
  update public.contracts set status = 'paused' where id = contract; delete from public.jobs where contract_id = contract and id <> job;
  perform tests.eq(private.roll_visits(), 0, 'a paused contract is not rolled');
  update public.contracts set status = 'active', ends_on = null where id = contract; delete from public.jobs where contract_id = contract and id <> job;
  update public.contracts set roll_ahead_weeks = 0 where id = contract;

  -- The rota: who may change it.
  perform tests.as_user(owner);
  perform tests.throws(format('select public.set_rota_slot(%L, %L, %L)', contract, crew, wd), '%Not allowed%', 'the Enterprise cannot change the vendor''s rota');
  perform tests.as_user(crew);
  perform tests.throws(format('select public.set_rota_slot(%L, %L, %L)', contract, crew, wd), '%Not allowed%', 'crew cannot');
  perform tests.as_user(vendor_u);
  perform tests.throws(format('select public.set_rota_slot(%L, %L, %L)', contract, owner, wd), '%not a cleaner in your team%', 'the person must be one of the vendor''s cleaners');
  perform tests.throws(format('select public.set_rota_slot(%L, %L, ''funday'')', contract, crew), '%Weekday%', 'the weekday must be real');
  perform tests.throws(format('select public.set_rota_slot(%L, %L, %L, ''boss'')', contract, crew, wd), '%lead or crew%', 'and the role');

  -- A rota applies to visits already booked and to visits booked later.
  perform tests.as_user(vendor_u);
  perform public.schedule_visits(contract, 3);
  perform public.set_rota_slot(contract, crew2, wd, 'lead');
  perform tests.as_su();
  perform tests.ok((select count(*) from public.jobs where contract_id = contract and private.job_weekday(id) = wd and scheduled_start > now()) >= 3, 'there are visits on that weekday');
  perform tests.eq((select count(*) from public.job_assignments a join public.jobs j on j.id = a.job_id where a.user_id = crew2 and j.contract_id = contract and a.role = 'lead'),
                   (select count(*) from public.jobs where contract_id = contract and private.job_weekday(id) = wd and status = 'matched' and scheduled_start > now()),
                   'the cleaner is on every not-yet-started visit on that weekday, as lead');
  perform tests.eq((select count(*) from public.job_assignments a join public.jobs j on j.id = a.job_id where a.user_id = crew2 and j.contract_id = contract and private.job_weekday(j.id) <> wd), 0::bigint, 'and on no other weekday');
  perform tests.eq((select count(*) from public.notifications where user_id = crew2 and event = 'job_assigned') > 0, true, 'and is told about their visits');
  -- visits booked later are crewed from the rota as they appear
  delete from public.jobs where contract_id = contract and id <> job and scheduled_start > now() + interval '8 days';
  perform tests.as_user(vendor_u);
  n := public.set_contract_rolling(contract, 4);
  perform tests.as_su();
  perform tests.eq((select count(*) from public.job_assignments a join public.jobs j on j.id = a.job_id where a.user_id = crew2 and j.contract_id = contract),
                   (select count(*) from public.jobs where contract_id = contract and private.job_weekday(id) = wd and status = 'matched'),
                   'visits rolled in later on that weekday get the cleaner automatically');
  perform tests.eq((select count(*) from public.job_assignments a join public.jobs j on j.id = a.job_id where a.user_id = crew2 and j.contract_id = contract and private.job_weekday(j.id) <> wd), 0::bigint, 'still none on other days');

  -- The cleaner is told about each visit the rota put them on: once for each, linking to it, with nothing private in it.
  perform tests.ok((select count(*) from public.job_assignments where user_id = crew2) >= 4, 'the rota put the cleaner on several visits');
  perform tests.eq((select count(*) from public.job_assignments a
                     where (select count(*) from public.notifications n where n.user_id = crew2 and n.event = 'job_assigned' and n.link = '/crew/' || a.job_id) = 1 and a.user_id = crew2),
                   (select count(*) from public.job_assignments where user_id = crew2),
                   'every visit the rota put them on has exactly one "you have a clean" note, linking to its job sheet');
  perform tests.eq((select count(*) from (select link from public.notifications where user_id = crew2 and event = 'job_assigned' group by link having count(*) > 1) d), 0::bigint, 'and no visit has two');
  perform tests.ok((select bool_and(body like 'You are on the clean %' and body not like '%£%' and body !~ '[A-Z]{1,2}[0-9][0-9A-Z]? ?[0-9][A-Z]{2}') from public.notifications where user_id = crew2 and event = 'job_assigned'), 'saying when, and carrying no money or address');
  perform tests.ok((select bool_and(category = 'jobs' and title = 'You have a clean to do') from public.notifications where user_id = crew2 and event = 'job_assigned'), 'in the jobs category with a plain title');
  perform tests.eq((select count(*) from public.notifications where user_id = crew and event = 'job_assigned' and link <> '/crew/' || (select id from public.jobs where id = job)), 0::bigint, 'and a cleaner not on the rota is told nothing about the rota''s visits');
  before_n := (select count(*) from public.notifications where user_id = crew2 and event = 'job_assigned');
  perform private.roll_visits();
  perform tests.eq((select count(*) from public.notifications where user_id = crew2 and event = 'job_assigned'), before_n, 'rolling again tells them nothing twice');

  -- Who reads the rota.
  perform tests.as_user(crew2); perform tests.eq((select count(*) from public.rota_slots), 1::bigint, 'a cleaner reads their own slots');
  perform tests.as_user(crew); perform tests.eq((select count(*) from public.rota_slots), 0::bigint, 'not another cleaner''s');
  perform tests.as_user(owner); perform tests.eq((select count(*) from public.rota_slots), 0::bigint, 'the Enterprise reads none');
  perform tests.as_user(vendor_u); perform tests.eq((select count(*) from public.rota_slots), 1::bigint, 'the vendor reads all');
  perform tests.as_su(); select id into slot from public.rota_slots where contract_id = contract limit 1;

  -- Taking someone off.
  perform tests.as_user(crew);
  perform tests.throws(format('select public.clear_rota_slot(%L)', slot), '%Not allowed%', 'crew cannot clear a slot');
  perform tests.as_user(vendor_u);
  perform public.clear_rota_slot(slot);
  perform tests.as_su();
  perform tests.eq((select count(*) from public.rota_slots), 0::bigint, 'the slot is gone');
  perform tests.eq((select count(*) from public.job_assignments a join public.jobs j on j.id = a.job_id where a.user_id = crew2 and j.contract_id = contract and j.status = 'matched' and j.scheduled_start > now()), 0::bigint, 'and so is the cleaner from the visits not yet started');
  perform tests.eq((select count(*) from public.job_assignments where job_id = job and user_id = crew), 1::bigint, 'while another cleaner''s assignment is untouched');

  -- Importing a rota.
  rows := jsonb_build_array(
    jsonb_build_object('line', 2, 'site', 'Rota Test Site', 'weekday', 'Monday', 'email', pg_temp.email_of(crew), 'role', ''),
    jsonb_build_object('line', 3, 'site', ' rota test site ', 'weekday', 'tue', 'email', upper(pg_temp.email_of(crew2)), 'role', 'Lead'));
  perform tests.as_user(outsider);
  perform tests.throws(format('select * from public.import_rota(%L, %L::jsonb)', vend, rows), '%Not allowed%', 'a stranger cannot import');
  perform tests.as_user(vendor_u);
  perform tests.eq((select count(*) from public.import_rota(vend, rows, true) where ok), 2::bigint, 'a check-only run passes both rows');
  perform tests.as_su(); perform tests.eq((select count(*) from public.rota_slots), 0::bigint, 'and saves nothing');
  perform tests.as_user(vendor_u);
  perform tests.eq((select count(*) from public.import_rota(vend, rows, false) where ok), 2::bigint, 'the real run passes both');
  perform tests.as_su();
  perform tests.eq((select count(*) from public.rota_slots), 2::bigint, 'and saves both');
  perform tests.eq((select role from public.rota_slots where user_id = crew), 'crew', 'an empty role means crew');
  perform tests.eq((select role from public.rota_slots where user_id = crew2), 'lead', 'and "Lead" is read as lead, whatever the case');
  perform tests.eq((select weekday from public.rota_slots where user_id = crew), 'mon', '"Monday" is read as mon');
  perform tests.as_user(vendor_u);
  perform public.import_rota(vend, rows, false);
  perform tests.as_su(); perform tests.eq((select count(*) from public.rota_slots), 2::bigint, 'importing the same file again changes nothing');

  -- One wrong row stops the whole file, and says which.
  delete from public.rota_slots;
  rows := jsonb_build_array(
    jsonb_build_object('line', 2, 'site', 'Rota Test Site', 'weekday', 'mon', 'email', pg_temp.email_of(crew)),
    jsonb_build_object('line', 3, 'site', 'Nowhere', 'weekday', 'mon', 'email', pg_temp.email_of(crew)),
    jsonb_build_object('line', 4, 'site', 'Rota Test Site', 'weekday', 'someday', 'email', pg_temp.email_of(crew)),
    jsonb_build_object('line', 5, 'site', 'Rota Test Site', 'weekday', 'mon', 'email', pg_temp.email_of(owner)),
    jsonb_build_object('line', 6, 'site', 'Rota Test Site', 'weekday', 'mon', 'email', pg_temp.email_of(crew), 'role', 'boss'));
  perform tests.as_user(vendor_u);
  perform tests.eq((select count(*) from public.import_rota(vend, rows, false) where ok), 1::bigint, 'only the good row passes');
  select * into r from public.import_rota(vend, rows, true) where line = 3; perform tests.ok(not r.ok and r.message like '%Nowhere%', 'an unknown site is named');
  select * into r from public.import_rota(vend, rows, true) where line = 4; perform tests.ok(not r.ok and r.message like '%weekday%', 'a bad weekday is explained');
  select * into r from public.import_rota(vend, rows, true) where line = 5; perform tests.ok(not r.ok and r.message like '%No cleaner in your team%', 'someone who is not on the team is refused');
  select * into r from public.import_rota(vend, rows, true) where line = 6; perform tests.ok(not r.ok and r.message like '%lead or crew%', 'a bad role is explained');
  perform tests.as_su(); perform tests.eq((select count(*) from public.rota_slots), 0::bigint, 'and the good row was not saved either: all or nothing');
  perform tests.as_user(vendor_u);
  perform tests.throws(format('select * from public.import_rota(%L, ''[]''::jsonb)', vend), '%no rows%', 'an empty file is refused');
  perform tests.throws(format('select * from public.import_rota(%L, (select jsonb_agg(jsonb_build_object(''line'', g)) from generate_series(1, 501) g))', vend), '%at most 500%', 'and one over 500 rows');
  perform tests.as_su();
end $$;
