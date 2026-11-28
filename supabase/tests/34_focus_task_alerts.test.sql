-- Focus task alerts: who is told when a task is raised, done or overdue, what the notes say, and the overdue list.
create function pg_temp.k(p_user uuid, p_key text) returns bigint language sql as $$
  select count(*) from public.notifications where user_id = p_user and dedupe_key = p_key $$;
create function pg_temp.ev(p_user uuid, p_event text) returns bigint language sql as $$
  select count(*) from public.notifications where user_id = p_user and event = p_event $$;

do $$
declare
  f jsonb; ent uuid; site uuid; vendor_org uuid; owner uuid; vendor_u uuid; crew uuid; job uuid;
  approver uuid := tests.mk_user('fa-approver'); viewer uuid := tests.mk_user('fa-viewer'); outsider uuid := tests.mk_user('fa-outsider');
  t_today uuid; t_plain uuid; t_vendor uuid; t_old uuid; t_done uuid; r record; n bigint;
begin
  f := tests.book_job('enterprise', array['mon','tue','wed','thu','fri','sat','sun'], '09:00');
  ent := (f ->> 'buyer_org')::uuid; site := (f ->> 'site')::uuid; vendor_org := (f ->> 'vendor_org')::uuid;
  owner := (f ->> 'buyer')::uuid; vendor_u := (f ->> 'vendor')::uuid; crew := (f ->> 'crew')::uuid; job := (f ->> 'job')::uuid;
  insert into public.memberships values (ent, approver, 'approver'), (ent, viewer, 'viewer');

  -- Raised by the Enterprise.
  perform tests.as_user(owner);
  t_today := public.raise_focus_task(site, vendor_org, 'Descale the shower heads', 'Changing rooms', 'today');
  t_plain := public.raise_focus_task(site, vendor_org, 'Dust the vents');
  perform tests.as_su();
  select * into r from public.focus_tasks where id = t_today;
  perform tests.ok(r.due_by is not null and r.due_by > now() and r.due_by <= now() + interval '25 hours', 'a task for today gets a time: the end of today');
  perform tests.ok((select due_by is null from public.focus_tasks where id = t_plain), 'an ordinary task has none');
  perform tests.eq(pg_temp.k(vendor_u, 'focus-raised:' || t_today), 1::bigint, 'the vendor''s admin is told the Enterprise raised one');
  perform tests.eq(pg_temp.k(crew, 'focus-raised:' || t_today), 0::bigint, 'the cleaner is not');
  perform tests.eq(pg_temp.ev(owner, 'focus_task_raised'), 0::bigint, 'nor is the Enterprise told about its own');
  select * into r from public.notifications where user_id = vendor_u and dedupe_key = 'focus-raised:' || t_today;
  perform tests.eq(r.category, 'jobs', 'in the jobs category'); perform tests.eq(r.link, '/pro/focus', 'linking to Focus tasks');
  perform tests.ok(r.body like '%Soft%' or r.body like '%Test buyer%', 'it names the Enterprise');
  perform tests.ok(r.body like '%today%', 'and says it is for today');
  perform tests.ok(r.body not like '%Descale%' and r.body not like '%shower%', 'but does not repeat what the task says (free text)');
  perform tests.ok(r.body not like '%£%' and r.body not like '%CO1%', 'and carries no money or address');

  -- Raised by the vendor: nobody is told.
  perform tests.as_user(vendor_u);
  t_vendor := public.raise_focus_task(site, vendor_org, 'Dust the neon sign', null, 'today');
  perform tests.as_su();
  perform tests.eq(pg_temp.ev(vendor_u, 'focus_task_raised'), 2::bigint, 'a task the vendor raised itself tells nobody (still just the Enterprise''s two)');
  perform tests.eq(pg_temp.ev(owner, 'focus_task_raised'), 0::bigint, 'and not the Enterprise');

  -- Done.
  perform tests.as_user(crew);
  perform public.set_focus_photo(t_today, 'post', t_today || '/post-1.jpg');
  perform public.complete_focus_task(t_today, job);
  perform public.set_focus_photo(t_vendor, 'post', t_vendor || '/post-1.jpg');
  perform public.complete_focus_task(t_vendor, job);
  perform tests.as_su();
  perform tests.eq(pg_temp.k(owner, 'focus-done:' || t_today), 1::bigint, 'the Enterprise owner is told its task is done');
  perform tests.eq(pg_temp.k(approver, 'focus-done:' || t_today), 1::bigint, 'and the approver');
  perform tests.eq(pg_temp.k(viewer, 'focus-done:' || t_today), 0::bigint, 'not a viewer');
  perform tests.eq(pg_temp.k(vendor_u, 'focus-done:' || t_today), 0::bigint, 'nor the vendor');
  perform tests.eq(pg_temp.ev(owner, 'focus_task_done'), 1::bigint, 'a vendor''s own finished task tells the Enterprise nothing');
  select * into r from public.notifications where user_id = owner and dedupe_key = 'focus-done:' || t_today;
  perform tests.eq(r.link, '/enterprise/focus', 'linking to the Enterprise''s Focus tasks'); perform tests.ok(r.body like '%Walk%' or r.body like '%Clean-Fit%', 'naming the vendor');

  -- Overdue.
  perform tests.as_user(owner);
  t_old := public.raise_focus_task(site, vendor_org, 'Mirrors', null, 'today');
  t_done := public.raise_focus_task(site, vendor_org, 'Old history', null, 'today');
  perform tests.as_su();
  update public.focus_tasks set due_by = now() - interval '3 hours' where id = t_old;
  update public.focus_tasks set due_by = now() - interval '3 days' where id = t_done;
  update public.focus_tasks set due_by = now() - interval '2 hours' where id = t_plain;
  perform private.notify_overdue_focus();
  perform tests.eq(pg_temp.k(vendor_u, 'focus-overdue-v:' || t_old), 1::bigint, 'the vendor is told a task is overdue');
  perform tests.eq(pg_temp.k(owner, 'focus-overdue-e:' || t_old), 1::bigint, 'and so is the Enterprise owner');
  perform tests.eq(pg_temp.k(approver, 'focus-overdue-e:' || t_old), 1::bigint, 'and the approver');
  perform tests.eq(pg_temp.k(viewer, 'focus-overdue-e:' || t_old), 0::bigint, 'not a viewer');
  perform tests.eq(pg_temp.k(crew, 'focus-overdue-v:' || t_old), 0::bigint, 'not the cleaner');
  perform tests.eq(pg_temp.k(vendor_u, 'focus-overdue-v:' || t_plain), 1::bigint, 'a task given a time later is announced too');
  perform tests.eq(pg_temp.k(vendor_u, 'focus-overdue-v:' || t_done), 0::bigint, 'one more than a day overdue is old history: not announced');
  perform tests.eq(pg_temp.k(vendor_u, 'focus-overdue-v:' || t_today), 0::bigint, 'a finished task is never overdue');
  n := pg_temp.ev(vendor_u, 'focus_task_overdue');
  perform private.notify_overdue_focus();
  perform tests.eq(pg_temp.ev(vendor_u, 'focus_task_overdue'), n, 'scanning again tells nobody twice');

  -- The overdue list.
  perform tests.as_user(vendor_u);
  perform tests.eq((select count(*) from public.overdue_focus_tasks(p_vendor => vendor_org)), 3::bigint, 'the vendor sees its overdue tasks (including the old one)');
  perform tests.eq((select body from public.overdue_focus_tasks(p_vendor => vendor_org) limit 1), 'Old history', 'the longest overdue first');
  perform tests.as_user(owner);
  perform tests.eq((select count(*) from public.overdue_focus_tasks(p_enterprise => ent)), 3::bigint, 'the Enterprise sees the same');
  perform tests.ok((select hours_overdue from public.overdue_focus_tasks(p_enterprise => ent) where body = 'Mirrors') between 2 and 4, 'with the hours overdue');
  perform tests.as_user(crew);
  perform tests.throws(format('select * from public.overdue_focus_tasks(p_vendor => %L)', vendor_org), '%Not allowed%', 'crew cannot read the list');
  perform tests.as_user(outsider);
  perform tests.throws(format('select * from public.overdue_focus_tasks(p_enterprise => %L)', ent), '%Not allowed%', 'a stranger cannot');
  perform tests.as_user(owner);
  perform tests.throws(format('select * from public.overdue_focus_tasks(p_vendor => %L)', vendor_org), '%Not allowed%', 'the Enterprise cannot ask as the vendor');
  perform tests.throws('select * from public.overdue_focus_tasks()', '%one vendor or one Enterprise%', 'one of the two is needed');
  perform tests.throws(format('select * from public.overdue_focus_tasks(%L, %L)', vendor_org, ent), '%one vendor or one Enterprise%', 'not both');
  perform tests.as_su();
end $$;
