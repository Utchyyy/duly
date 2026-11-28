-- Focus tasks: who may raise, photograph, finish and see them, and what finishing needs.
do $$
declare
  f jsonb; ent uuid; site uuid; vendor_org uuid; owner uuid; vendor_u uuid; crew uuid; job uuid;
  outsider uuid := tests.mk_user('focus-outsider'); viewer uuid := tests.mk_user('focus-viewer'); mgr uuid := tests.mk_user('focus-manager');
  t1 uuid; t2 uuid; t3 uuid; r public.focus_tasks;
begin
  f := tests.book_job('enterprise', array['mon','tue','wed','thu','fri','sat','sun'], '09:00');
  ent := (f ->> 'buyer_org')::uuid; site := (f ->> 'site')::uuid; vendor_org := (f ->> 'vendor_org')::uuid;
  owner := (f ->> 'buyer')::uuid; vendor_u := (f ->> 'vendor')::uuid; crew := (f ->> 'crew')::uuid; job := (f ->> 'job')::uuid;
  insert into public.site_access (site_id, user_id, role) values (site, viewer, 'viewer'), (site, mgr, 'manager');

  -- Raising.
  perform tests.as_user(outsider);
  perform tests.throws(format('select public.raise_focus_task(%L, %L, ''Clean the sign'')', site, vendor_org), '%Not allowed%', 'a stranger cannot raise a task');
  perform tests.as_user(crew);
  perform tests.throws(format('select public.raise_focus_task(%L, %L, ''Clean the sign'')', site, vendor_org), '%Not allowed%', 'crew cannot raise one');
  perform tests.as_user(viewer);
  perform tests.throws(format('select public.raise_focus_task(%L, %L, ''Clean the sign'')', site, vendor_org), '%Not allowed%', 'a site viewer cannot');
  perform tests.as_user(vendor_u);
  perform tests.throws(format('select public.raise_focus_task(%L, %L, ''   '')', site, vendor_org), '%Say what%', 'an empty task is refused');
  perform tests.throws(format('select public.raise_focus_task(%L, %L, ''x'', null, ''whenever'')', site, vendor_org), '%urgency%', 'a made-up urgency is refused');
  t1 := public.raise_focus_task(site, vendor_org, '  Descale the shower heads ', 'Ladies Changing Room', 'today');
  select * into r from public.focus_tasks where id = t1;
  perform tests.eq(r.body, 'Descale the shower heads', 'the text is trimmed'); perform tests.eq(r.raised_by_side, 'vendor', 'the vendor raised it');
  perform tests.eq(r.status, 'open', 'it starts open'); perform tests.eq(r.urgency, 'today', 'with its urgency');
  perform tests.as_user(owner);
  t2 := public.raise_focus_task(site, vendor_org, 'Dust the vents');
  perform tests.eq((select raised_by_side from public.focus_tasks where id = t2), 'enterprise', 'the Enterprise owner raised the second');
  perform tests.as_user(mgr);
  perform tests.ok(public.raise_focus_task(site, vendor_org, 'Mirrors') is not null, 'a site manager can raise one too');
  perform tests.as_user((f ->> 'admin')::uuid);
  perform tests.throws(format('select public.raise_focus_task(%L, %L, ''x'')', site, (f ->> 'duly_org')), '%does not clean%', 'the vendor must clean the site (Duly is not a cleaner here)');
  t3 := public.raise_focus_task(site, vendor_org, 'Duly raised');
  perform tests.eq((select raised_by_side from public.focus_tasks where id = t3), 'duly', 'Duly staff can raise one for a vendor that cleans the site');

  -- Who sees them.
  perform tests.as_user(crew); perform tests.eq((select count(*) from public.focus_tasks), 4::bigint, 'the cleaner at the site sees the tasks');
  perform tests.as_user(viewer); perform tests.eq((select count(*) from public.focus_tasks), 4::bigint, 'a site viewer sees them');
  perform tests.as_user(outsider); perform tests.eq((select count(*) from public.focus_tasks), 0::bigint, 'a stranger sees none');
  perform tests.as_user(owner);
  update public.focus_tasks set status = 'done' where id = t1; delete from public.focus_tasks where id = t1;
  perform tests.eq((select status from public.focus_tasks where id = t1), 'open', 'the table cannot be written directly: the update and delete change nothing');

  -- The files themselves.
  perform tests.as_user(crew);
  insert into storage.objects (bucket_id, name) values ('focus-evidence', t1 || '/pre-1.jpg'), ('focus-evidence', t1 || '/post-1.jpg');
  perform tests.throws(format('insert into storage.objects (bucket_id, name) values (''focus-evidence'', %L)', t1 || '/deep/pre-2.jpg'), '%row-level security%', 'a file sits directly under its task');
  perform tests.throws(format('insert into storage.objects (bucket_id, name) values (''focus-evidence'', %L)', gen_random_uuid() || '/pre-1.jpg'), '%row-level security%', 'and only under a task that exists');
  perform tests.as_user(owner);
  perform tests.throws(format('insert into storage.objects (bucket_id, name) values (''focus-evidence'', %L)', t1 || '/pre-3.jpg'), '%row-level security%', 'the Enterprise cannot upload');
  perform tests.eq((select count(*) from storage.objects where bucket_id = 'focus-evidence'), 2::bigint, 'but it can open the photos');
  perform tests.as_user(outsider);
  perform tests.eq((select count(*) from storage.objects where bucket_id = 'focus-evidence'), 0::bigint, 'a stranger sees no photos');
  perform tests.throws(format('insert into storage.objects (bucket_id, name) values (''focus-evidence'', %L)', t1 || '/pre-4.jpg'), '%row-level security%', 'and cannot upload');

  -- Photos and finishing.
  perform tests.as_user(crew);
  perform tests.throws(format('select public.complete_focus_task(%L)', t1), '%after photo%', 'cannot finish without the after photo');
  perform tests.throws(format('select public.set_focus_photo(%L, ''post'', ''%s/other.jpg'')', t1, t1), '%does not belong%', 'a file must be named for its kind');
  perform tests.throws(format('select public.set_focus_photo(%L, ''post'', ''%s/post-1.jpg'')', t1, t2), '%does not belong%', 'and sit under its own task');
  perform tests.throws(format('select public.set_focus_photo(%L, ''mid'', ''%s/mid-1.jpg'')', t1, t1), '%before (pre) or an after%', 'only pre or post');
  perform public.set_focus_photo(t1, 'pre', t1 || '/pre-1.jpg', now() - interval '10 minutes');
  perform public.set_focus_photo(t1, 'post', t1 || '/post-1.jpg');
  perform tests.as_user(owner);
  perform tests.throws(format('select public.set_focus_photo(%L, ''post'', ''%s/post-2.jpg'')', t1, t1), '%Not allowed%', 'the Enterprise does not add photos');
  perform tests.throws(format('select public.complete_focus_task(%L)', t1), '%Not allowed%', 'nor finish');
  perform tests.as_user(crew);
  perform tests.throws(format('select public.complete_focus_task(%L, %L)', t1, (f ->> 'duly_org')), '%not this vendor%', 'the visit named must be the vendor''s at this site');
  perform public.complete_focus_task(t1, job);
  select * into r from public.focus_tasks where id = t1;
  perform tests.eq(r.status, 'done', 'finished'); perform tests.eq(r.done_by, crew, 'by the cleaner'); perform tests.eq(r.job_id, job, 'on the visit named');
  perform tests.ok(r.done_at is not null and r.pre_taken_at is not null and r.post_taken_at is not null, 'with its times');
  perform tests.throws(format('select public.set_focus_photo(%L, ''post'', ''%s/post-9.jpg'')', t1, t1), '%Not allowed%', 'a finished task takes no more photos');
  perform tests.throws(format('select public.complete_focus_task(%L)', t1), '%Not allowed%', 'and cannot be finished twice');

  -- Cancelling.
  perform tests.as_user(crew);
  perform tests.throws(format('select public.cancel_focus_task(%L)', t2), '%Not allowed%', 'crew cannot cancel');
  perform tests.as_user(vendor_u);
  perform tests.throws(format('select public.cancel_focus_task(%L)', t2), '%Not allowed%', 'the vendor cannot cancel a task the Enterprise raised');
  perform tests.as_user(owner);
  perform public.cancel_focus_task(t2);
  perform tests.eq((select status from public.focus_tasks where id = t2), 'cancelled', 'the Enterprise cancels its own');
  perform tests.throws(format('select public.cancel_focus_task(%L)', t1), '%open task%', 'a finished task cannot be cancelled');
  perform tests.as_user(crew);
  perform tests.throws(format('select public.complete_focus_task(%L)', t2), '%Not allowed%', 'a cancelled task cannot be finished');
  perform tests.as_su();
  perform tests.ok((select count(*) from public.audit_log where table_name = 'focus_tasks') >= 5, 'the audit trail recorded the task''s life');
  perform tests.as_anon();
  perform tests.throws(format('select public.raise_focus_task(%L, %L, ''x'')', site, vendor_org), '%denied%', 'signed-out visitors cannot raise');
  perform tests.as_su();
end $$;
