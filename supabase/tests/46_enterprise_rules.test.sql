-- An Enterprise's brief cannot be locked incomplete, and a quote cannot be accepted when nothing would be planned.
create function pg_temp.email_of(u uuid) returns text language sql security definer as $$ select email::text from auth.users where id = u $$;
create function pg_temp.plan() returns jsonb language sql as $$
  select '{"sections":[{"id":"s1","name":"Public areas","subsections":[{"id":"s1-1","name":"Reception","brief_area_id":null,"areas":[
    {"id":"s1-1-1","name":"Floors","days":{"mon":"mop"}}]}]}]}'::jsonb
$$;
create function pg_temp.legend() returns jsonb language sql as $$
  select jsonb_build_object('scrub', jsonb_build_object('label', 'Scrub', 'minutes', 5), 'wash', jsonb_build_object('label', 'Wash', 'minutes', 6),
                            'clean', jsonb_build_object('label', 'Clean', 'minutes', 3), 'mop', jsonb_build_object('label', 'Mop', 'minutes', 4))
$$;

do $$
declare
  admin_u uuid := tests.mk_user('admin'); owner1 uuid := tests.mk_user('ent-owner'); vend_u uuid := tests.mk_user('vendor-admin');
  duly_org uuid; ent uuid; vend uuid; site uuid; b uuid; quote uuid; job uuid;
begin
  select id into duly_org from public.organisations where kind = 'platform';
  insert into public.memberships values (duly_org, admin_u, 'platform_admin');
  perform tests.as_user(admin_u);
  ent := public.admin_create_enterprise('Soft FM One', pg_temp.email_of(owner1));
  vend := public.admin_create_vendor('Vendor Co', pg_temp.email_of(vend_u));
  perform public.admin_set_vendor_onboarded(vend, true);
  perform tests.as_user(owner1);
  perform public.enterprise_join_vendor(ent, vend);
  insert into public.sites (org_id, name, address_line1, town, postcode, lat, lng) values (ent, 'HQ', '1 High St', 'Colchester', 'CO1 1AA', 51.89, 0.9) returning id into site;
  insert into public.briefs (buyer_org_id, site_id, title) values (ent, site, 'Facility') returning id into b;
  insert into public.brief_versions (brief_id, version) values (b, 1);

  -- Locking an incomplete Enterprise brief.
  perform tests.throws(format('update public.brief_versions set locked_at = now() where brief_id = %L', b), '%Describe what you expect%', 'a brief with no summary cannot be locked');
  update public.brief_versions set summary = '   ' where brief_id = b;
  perform tests.throws(format('update public.brief_versions set locked_at = now() where brief_id = %L', b), '%Describe what you expect%', 'a blank summary does not count');
  update public.brief_versions set summary = 'Whole facility clean and safe before opening' where brief_id = b;
  perform tests.throws(format('update public.brief_versions set locked_at = now() where brief_id = %L', b), '%Pick the days%', 'nor with no visit days');
  update public.brief_versions set preferred_days = array['mon'] where brief_id = b;
  perform tests.throws(format('update public.brief_versions set locked_at = now() where brief_id = %L', b), '%start and end time%', 'nor with no times');
  update public.brief_versions set preferred_start = '06:00' where brief_id = b;
  perform tests.throws(format('update public.brief_versions set locked_at = now() where brief_id = %L', b), '%start and end time%', 'nor with only a start');
  update public.brief_versions set preferred_end = '09:30' where brief_id = b;
  update public.brief_versions set locked_at = now(), locked_by = auth.uid() where brief_id = b;
  perform tests.ok((select locked_at is not null from public.brief_versions where brief_id = b), 'a complete brief locks');

  -- Accepting a quote when nothing would be planned.
  insert into public.quotes (brief_id, brief_version, vendor_org_id) values (b, 1, vend) returning id into quote;
  perform tests.as_user(vend_u);
  perform public.submit_quote(quote);
  perform tests.as_user(owner1);
  perform tests.throws(format('select public.accept_quote(%L, now() + interval ''1 day'')', quote), '%has not sent its work schedule%', 'a quote with no schedule, on a brief with no areas, cannot be accepted');
  perform tests.as_user(vend_u);
  insert into public.work_schedules (quote_id, legend, plan) values (quote, pg_temp.legend(), pg_temp.plan());
  perform tests.as_user(owner1);
  perform tests.throws(format('select public.accept_quote(%L, now() + interval ''1 day'')', quote), '%has not sent its work schedule%', 'a draft schedule does not count');
  perform tests.as_user(vend_u);
  update public.work_schedules set status = 'submitted' where quote_id = quote;
  perform tests.as_user(owner1);
  job := public.accept_quote(quote, now() + interval '1 day');
  perform tests.ok(job is not null, 'once the vendor has sent its schedule, it can be accepted');
  perform tests.as_su();
  perform tests.eq((select status from public.work_schedules where quote_id = quote), 'locked', 'and the schedule locks');
  perform tests.eq((select round(extract(epoch from (scheduled_end - scheduled_start)) / 60)::int from public.jobs where id = job), 210, 'the visit is the Enterprise''s 06:00 to 09:30 window');
end $$;
