-- Focus tasks in the monthly SLA pack: what is counted, what is not, and that a frozen month keeps its figures.
do $$
declare
  f jsonb; job uuid; ent uuid; vend uuid; vendor_u uuid; owner uuid; crew uuid; site uuid;
  ta uuid; tb uuid; tc uuid; td uuid; te uuid; tf uuid; r record; v_snap jsonb; m date := date_trunc('month', now() - interval '2 months')::date;
  inmonth timestamptz;
begin
  f := tests.book_job('enterprise', array['mon','tue','wed','thu','fri','sat','sun'], '09:00');
  job := (f ->> 'job')::uuid; ent := (f ->> 'buyer_org')::uuid; vend := (f ->> 'vendor_org')::uuid; vendor_u := (f ->> 'vendor')::uuid;
  owner := (f ->> 'buyer')::uuid; crew := (f ->> 'crew')::uuid; site := (f ->> 'site')::uuid;
  inmonth := (m + 4)::timestamptz + interval '10 hours';
  update public.jobs set scheduled_start = (m + 3)::timestamptz + interval '10 hours', scheduled_end = (m + 3)::timestamptz + interval '12 hours' where id = job;
  -- other tests in this shared database may have left focus tasks for this vendor; they are on other sites, so this site's row is ours alone.

  perform tests.as_user(owner);
  ta := public.raise_focus_task(site, vend, 'On time');
  tb := public.raise_focus_task(site, vend, 'Done late', null, 'today');
  tc := public.raise_focus_task(site, vend, 'Cancelled');
  te := public.raise_focus_task(site, vend, 'Still open and late');
  tf := public.raise_focus_task(site, vend, 'Next month');
  perform public.cancel_focus_task(tc);
  perform tests.as_user(vendor_u);
  td := public.raise_focus_task(site, vend, 'The vendor''s own');
  perform tests.as_user(crew);
  perform public.set_focus_photo(ta, 'post', ta || '/post-1.jpg'); perform public.complete_focus_task(ta, job);
  perform public.set_focus_photo(tb, 'post', tb || '/post-1.jpg'); perform public.complete_focus_task(tb, job);
  perform tests.as_su();
  update public.focus_tasks set created_at = inmonth where id in (ta, tb, tc, td, te);
  update public.focus_tasks set created_at = (m + 40)::timestamptz where id = tf;
  update public.focus_tasks set due_by = inmonth + interval '2 hours', done_at = inmonth + interval '1 hour' where id = ta;      -- done early
  update public.focus_tasks set due_by = inmonth + interval '1 hour', done_at = inmonth + interval '5 hours' where id = tb;       -- done late
  update public.focus_tasks set due_by = inmonth + interval '1 day' where id = te;                                                -- open, past its time
  update public.focus_tasks set due_by = null where id = td;

  select * into r from private.sla_pack_rows(ent, m) where is_vendor_total;
  perform tests.eq(r.focus_asked, 3, 'the pack counts the tasks the Enterprise asked for in the month: not the cancelled one, the vendor''s own or next month''s');
  perform tests.eq(r.focus_done, 2, 'two are done');
  perform tests.eq(r.focus_on_time, 1, 'one of them by its time');
  perform tests.eq(r.focus_overdue, 1, 'and one is still open past its time');
  select * into r from private.sla_pack_rows(ent, m) where not is_vendor_total and site_id = site;
  perform tests.ok(r.focus_asked = 3 and r.focus_done = 2 and r.focus_on_time = 1 and r.focus_overdue = 1, 'the site row carries the same figures');
  perform tests.as_user(owner);
  perform tests.eq((select focus_asked from public.enterprise_sla_pack(ent, m) where is_vendor_total), 3, 'the Enterprise reads them through its own pack');
  perform tests.as_su();

  -- Frozen.
  perform tests.ok(private.take_sla_snapshot(ent, m, null, 'manual'), 'the month is frozen');
  select pack into v_snap from public.enterprise_sla_snapshots where enterprise_org_id = ent and month = m;
  perform tests.eq((v_snap -> 0 ->> 'focus_asked')::integer, 3, 'the snapshot stored the focus figures');
  update public.focus_tasks set status = 'cancelled' where id = te;
  select * into r from private.sla_pack_rows(ent, m) where is_vendor_total;
  perform tests.eq(r.focus_asked, 2, 'a later cancellation changes the live figure');
  perform tests.eq((select (pack -> 0 ->> 'focus_asked')::integer from public.enterprise_sla_snapshots where enterprise_org_id = ent and month = m), 3, 'but not the frozen one');
end $$;
