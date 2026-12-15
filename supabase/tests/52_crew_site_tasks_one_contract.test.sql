-- Crew on site add, reword and remove the vendor's own one-off tasks; and a vendor cannot hold two active contracts for the same work at a site.
do $$
declare
  f jsonb; site uuid; vendor_org uuid; owner uuid; vendor_u uuid; crew uuid; job uuid; contract uuid; brief uuid;
  other_crew uuid := tests.mk_user('other-crew'); t1 uuid; t2 uuid; t3 uuid; n bigint; c record;
begin
  f := tests.book_job('enterprise', array['mon','tue','wed','thu','fri','sat','sun'], '09:00');
  site := (f ->> 'site')::uuid; vendor_org := (f ->> 'vendor_org')::uuid; owner := (f ->> 'buyer')::uuid; vendor_u := (f ->> 'vendor')::uuid;
  crew := (f ->> 'crew')::uuid; job := (f ->> 'job')::uuid; contract := (f ->> 'contract')::uuid; brief := (f ->> 'brief')::uuid;

  -- Before checking in the cleaner is not on site, so cannot add a task.
  perform tests.as_user(crew);
  perform tests.throws(format('select public.raise_focus_task(%L, %L, ''Wipe the neon sign'')', site, vendor_org), '%Not allowed%', 'a cleaner who has not checked in cannot add a task');
  perform public.check_in(job, 51.8893, 0.9043);
  t1 := public.raise_focus_task(site, vendor_org, 'Wipe the neon sign', 'Reception');
  perform tests.eq((select raised_by_side from public.focus_tasks where id = t1), 'vendor', 'on site the cleaner adds a task, which is the vendor''s');
  perform tests.eq(public.raise_focus_task(site, vendor_org, '  wipe the NEON sign ', 'reception'), t1, 'adding the same words again returns the task already open, not a second');
  perform tests.eq((select count(*) from public.focus_tasks where site_id = site), 1::bigint, 'one task, not two');

  -- Reword and remove.
  perform public.update_focus_task(t1, 'Wipe the neon sign and the mirror', 'Reception desk');
  perform tests.ok((select body = 'Wipe the neon sign and the mirror' and area_name = 'Reception desk' from public.focus_tasks where id = t1), 'the cleaner rewords it and moves it');
  perform tests.throws(format('select public.update_focus_task(%L, ''  '')', t1), '%Say what%', 'an empty wording is refused');
  perform public.update_focus_task(t1, 'Wipe the neon sign and the mirror', null);
  perform tests.ok((select area_name is null from public.focus_tasks where id = t1), 'the place can be cleared');
  perform public.cancel_focus_task(t1);
  perform tests.eq((select status from public.focus_tasks where id = t1), 'cancelled', 'and removes it');
  perform tests.throws(format('select public.update_focus_task(%L, ''again'')', t1), '%open task%', 'a removed task cannot be reworded');

  -- A colleague's task, the vendor's staff, the Enterprise's task, a cleaner who is not on site.
  perform tests.as_user(vendor_u);
  t2 := public.raise_focus_task(site, vendor_org, 'Descale the taps');
  perform tests.as_user(crew);
  perform public.update_focus_task(t2, 'Descale the taps and shower heads');
  perform tests.ok((select body like '%shower heads' from public.focus_tasks where id = t2), 'the cleaner on site can reword a task the vendor''s staff raised');
  perform tests.as_user(owner);
  t3 := public.raise_focus_task(site, vendor_org, 'Dust the vents');
  perform tests.as_user(crew);
  perform tests.throws(format('select public.update_focus_task(%L, ''Skip the vents'')', t3), '%Not allowed%', 'but not one the Enterprise raised');
  perform tests.throws(format('select public.cancel_focus_task(%L)', t3), '%Not allowed%', 'nor remove it');
  perform tests.as_user(vendor_u);
  perform tests.throws(format('select public.update_focus_task(%L, ''Skip the vents'')', t3), '%Not allowed%', 'the vendor''s staff cannot either');
  perform public.update_focus_task(t2, 'Descale the taps');
  perform public.cancel_focus_task(t2);
  perform tests.eq((select status from public.focus_tasks where id = t2), 'cancelled', 'the vendor''s staff can remove the vendor''s own task (it used to be refused)');
  perform tests.as_user(owner);
  perform public.update_focus_task(t3, 'Dust the vents and fans');
  perform tests.ok((select body = 'Dust the vents and fans' from public.focus_tasks where id = t3), 'the Enterprise rewords its own');
  perform tests.as_user(other_crew);
  perform tests.throws(format('select public.update_focus_task(%L, ''x'')', t3), '%Not allowed%', 'a stranger cannot reword');
  perform tests.throws(format('select public.raise_focus_task(%L, %L, ''x'')', site, vendor_org), '%Not allowed%', 'nor add a task');
  perform tests.as_anon();
  perform tests.throws(format('select public.update_focus_task(%L, ''x'')', t3), '%denied%', 'signed-out visitors cannot');
  perform tests.as_su();

  -- One active contract per site, vendor and days.
  select * into c from public.contracts where id = contract;
  perform tests.throws(format('insert into public.contracts (buyer_org_id, vendor_org_id, site_id, brief_id, brief_version, quote_id, status, starts_on)
    values (%L, %L, %L, %L, %s, %L, ''active'', %L)', c.buyer_org_id, c.vendor_org_id, c.site_id, c.brief_id, c.brief_version, c.quote_id, c.starts_on),
    '%already has an active contract%', 'a second active contract for the same vendor, site and days is refused');
  insert into public.contracts (buyer_org_id, vendor_org_id, site_id, brief_id, brief_version, quote_id, status, starts_on)
    values (c.buyer_org_id, c.vendor_org_id, c.site_id, c.brief_id, c.brief_version, c.quote_id, 'draft', c.starts_on) returning id into contract;
  perform tests.throws(format('update public.contracts set status = ''active'' where id = %L', contract), '%already has an active contract%', 'and so is activating one');
  perform tests.eq((select count(*) from public.contracts where site_id = c.site_id and status = 'active'), 1::bigint, 'one active contract stands');
  -- a contract that ended before the new one starts does not clash
  update public.contracts set ends_on = c.starts_on - 1 where id = (f ->> 'contract')::uuid;
  update public.contracts set status = 'active', starts_on = c.starts_on + 7 where id = contract;
  perform tests.eq((select status::text from public.contracts where id = contract), 'active', 'a later contract is fine once the first has ended');
end $$;
