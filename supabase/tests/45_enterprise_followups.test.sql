-- An Enterprise's AI draft becomes a summary, not timed areas; a vendor is told when an Enterprise puts it on its roster.

create function pg_temp.email_of(u uuid) returns text language sql security definer as $$ select email::text from auth.users where id = u $$;
create function pg_temp.sample_draft() returns jsonb language sql as $$
  select '{
    "title": "Weekly facility clean",
    "site": {"name": "Gym One", "address": "1 Quay Street", "postcode": "co1 1aa", "town": "Colchester", "access_notes": "Key safe"},
    "visits": {"days": ["tue", "thu"], "start_time": "18:00"},
    "sections": [
      {"name": "Clinical", "areas": [
        {"name": "Surgery 1", "area_type": "clinical", "minutes": 45, "minutes_source": "stated", "standards": ["Surfaces disinfected", "Floor mopped dry"]},
        {"name": "Waiting room", "area_type": "reception", "minutes": 20, "minutes_source": "estimated", "standards": []}]}
    ],
    "assumptions": [], "questions": []
  }'::jsonb
$$;

do $$
declare
  admin_u uuid := tests.mk_user('admin'); owner1 uuid := tests.mk_user('ent-owner'); vend_u uuid := tests.mk_user('vendor-admin');
  disp uuid := tests.mk_user('dispatcher'); crew uuid := tests.mk_user('crew');
  duly_org uuid; ent uuid; vend uuid; item uuid; brief uuid; v record; n int;
begin
  select id into duly_org from public.organisations where kind = 'platform';
  insert into public.memberships values (duly_org, admin_u, 'platform_admin');
  perform tests.as_user(admin_u);
  ent := public.admin_create_enterprise('Soft FM One', pg_temp.email_of(owner1));
  vend := public.admin_create_vendor('Vendor Co', pg_temp.email_of(vend_u));
  perform public.admin_set_vendor_onboarded(vend, true);
  perform tests.as_su();
  insert into public.memberships values (vend, disp, 'dispatcher'), (vend, crew, 'operative');
  insert into public.memberships values ((select id from public.organisations where name = 'Clean-Fit'), tests.mk_user('cleanfit-admin'), 'vendor_admin');

  -- AI drafting for an Enterprise.
  perform tests.as_user(owner1);
  insert into public.approval_queue (org_id, source, draft) values (ent, '{"generated_by":"ai"}', pg_temp.sample_draft()) returning id into item;
  brief := public.approve_brief_draft(item, pg_temp.sample_draft(), null, 51.89, 0.9);
  select * into v from public.brief_versions where brief_id = brief and version = 1;
  perform tests.eq(v.schedule, '[]'::jsonb, 'an approved Enterprise draft carries no timed areas');
  perform tests.ok(v.summary like '%Clinical: Surgery 1 (Surfaces disinfected; Floor mopped dry)%', 'the document''s areas and standards are in the summary');
  perform tests.ok(v.summary like '%Clinical: Waiting room%' and v.summary not like '%45%' and v.summary not like '%minutes%', 'with an area that had no standards, and no minutes');
  perform tests.eq(v.preferred_days, array['tue', 'thu'], 'the visit days still come across');
  perform tests.eq(v.preferred_start::text, '18:00:00', 'and the start time');
  perform tests.ok(v.preferred_end is null, 'the Enterprise sets the end itself');

  -- The vendor is told when an Enterprise puts it on its roster.
  perform tests.as_user(vend_u);
  perform tests.eq((select count(*)::int from public.notifications where event = 'added_to_enterprise_roster'), 0, 'nothing yet');
  perform tests.as_user(owner1);
  perform public.enterprise_join_vendor(ent, vend);
  perform tests.as_user(vend_u);
  select count(*)::int into n from public.notifications where event = 'added_to_enterprise_roster';
  perform tests.eq(n, 1, 'the vendor admin is told');
  perform tests.ok((select body from public.notifications where event = 'added_to_enterprise_roster') not like '%@%', 'without any address in it');
  perform tests.as_user(disp);
  perform tests.eq((select count(*)::int from public.notifications where event = 'added_to_enterprise_roster'), 1, 'and so is a dispatcher');
  perform tests.as_user(crew);
  perform tests.eq((select count(*)::int from public.notifications where event = 'added_to_enterprise_roster'), 0, 'but not a cleaner');
  perform tests.as_user(owner1);
  perform public.enterprise_join_vendor(ent, vend);
  perform tests.as_user(vend_u);
  perform tests.eq((select count(*)::int from public.notifications where event = 'added_to_enterprise_roster'), 1, 'adding again does not tell it twice');

  -- A vendor Duly puts on the roster (invited) is not told until the Enterprise accepts it.
  perform tests.as_su();
  select count(*)::int into n from public.notifications nn join public.organisations o on o.id = nn.org_id where o.name = 'Clean-Fit' and nn.event = 'added_to_enterprise_roster';
  perform tests.as_user(admin_u);
  perform public.enterprise_add_vendor(ent, (select id from public.organisations where name = 'Clean-Fit'));
  perform tests.as_su();
  perform tests.eq((select count(*)::int from public.notifications nn join public.organisations o on o.id = nn.org_id where o.name = 'Clean-Fit' and nn.event = 'added_to_enterprise_roster'), n, 'an invited vendor is not told yet');
  perform tests.as_user(owner1);
  perform public.enterprise_set_vendor_status(ent, (select id from public.organisations where name = 'Clean-Fit'), 'active');
  perform tests.as_su();
  perform tests.ok((select count(*)::int from public.notifications nn join public.organisations o on o.id = nn.org_id where o.name = 'Clean-Fit' and nn.event = 'added_to_enterprise_roster') > n, 'it is told when the Enterprise accepts it');
end $$;
