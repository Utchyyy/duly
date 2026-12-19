-- Vendor protocols: staff write them, only a vendor administrator approves, the crew see approved ones for their areas.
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
  return jsonb_build_object('crew', crew_u, 'job', job, 'buyer', buyer_u, 'vadmin', vendor_u, 'vend', vend);
end $$;

do $$
declare f jsonb; job uuid; crew uuid; vend uuid; vadmin uuid; disp uuid; buyer uuid; pid uuid; n int; ok boolean;
begin
  f := pg_temp.book(); job := (f ->> 'job')::uuid; crew := (f ->> 'crew')::uuid;
  vend := (f ->> 'vend')::uuid; vadmin := (f ->> 'vadmin')::uuid; buyer := (f ->> 'buyer')::uuid;
  disp := tests.mk_user('dispatcher'); insert into public.memberships values (vend, disp, 'dispatcher');

  perform tests.as_user(disp);
  pid := public.save_protocol(vend, null, '{"title":"Shower drains","surface":"Tile","contamination":"Limescale","method":"scrub","steps":"Apply, wait, scrub, rinse","contact_minutes":5,"ppe":"Gloves"}'::jsonb);
  perform public.set_protocol_links(pid, array['shower drains']);
  perform tests.eq((select status from public.vendor_protocols where id = pid), 'draft', 'a new protocol starts as a draft');

  perform tests.as_user(crew);
  perform tests.eq((select count(*) from public.job_protocols(job))::int, 0, 'the crew see nothing while it is a draft');
  perform tests.ok(not exists (select 1 from public.vendor_protocols), 'the crew cannot read the protocol table');

  perform tests.as_user(disp);
  perform public.submit_protocol(pid);
  begin perform public.review_protocol(pid, true); ok := false; exception when others then ok := true; end;
  perform tests.ok(ok, 'dispatcher staff cannot approve');

  perform tests.as_user(vadmin);
  begin perform public.review_protocol(pid, false, ''); ok := false; exception when others then ok := true; end;
  perform tests.ok(ok, 'a rejection needs a reason');
  perform public.review_protocol(pid, true, null);
  perform tests.eq((select status from public.vendor_protocols where id = pid), 'approved', 'the vendor administrator approves');

  perform tests.as_user(crew);
  select count(*) into n from public.job_protocols(job) where item_id = 'r1';
  perform tests.eq(n, 1, 'the crew see it on the matching area, whatever the case of the name');
  perform tests.eq((select count(*) from public.job_protocols(job) where item_id = 'r2')::int, 0, 'and not on other areas');

  perform tests.as_user(buyer);
  begin perform public.job_protocols(job); ok := false; exception when others then ok := true; end;
  perform tests.ok(ok, 'the buyer side cannot read protocols');

  perform tests.as_user(disp);
  perform public.save_protocol(vend, pid, '{"title":"Shower drains","surface":"Tile","contamination":"Limescale","method":"scrub","steps":"Apply, wait 10 minutes, scrub, rinse","contact_minutes":10}'::jsonb);
  perform tests.eq((select status from public.vendor_protocols where id = pid), 'draft', 'changing the words takes an approval back to draft');
  perform tests.as_user(crew);
  perform tests.eq((select count(*) from public.job_protocols(job))::int, 0, 'and the crew stop seeing it');

  perform tests.as_su();
  perform tests.ok((select count(*) from public.audit_log where table_name = 'vendor_protocols') >= 3, 'creating and deciding are in the audit trail');
end $$;
