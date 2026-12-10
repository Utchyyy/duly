-- Duly onboarding a vendor tells its admin and dispatcher staff once, with nothing Duly typed and no Enterprise named.
create function pg_temp.email_of(u uuid) returns text language sql security definer as $$ select email::text from auth.users where id = u $$;

do $$
declare
  admin_u uuid := tests.mk_user('admin'); vend_u uuid := tests.mk_user('vendor-admin'); crew_u uuid := tests.mk_user('crew');
  duly_org uuid; vend uuid; n bigint; r record;
begin
  select id into duly_org from public.organisations where kind = 'platform';
  insert into public.memberships values (duly_org, admin_u, 'platform_admin');
  perform tests.as_user(admin_u);
  vend := public.admin_create_vendor('Onboard Me Ltd', pg_temp.email_of(vend_u));
  perform tests.as_su();
  insert into public.memberships values (vend, crew_u, 'operative');
  perform tests.eq((select count(*) from public.notifications where event = 'vendor_onboarded' and user_id = vend_u), 0::bigint, 'nothing before it is onboarded');

  perform tests.as_user(admin_u);
  perform public.admin_set_vendor_onboarded(vend, true, 'Internal: insurance chased twice');
  perform tests.as_su();
  select * into r from public.notifications where event = 'vendor_onboarded' and user_id = vend_u;
  perform tests.ok(r.id is not null, 'the vendor administrator is told');
  perform tests.eq(r.category, 'verification', 'in the verification category, so the email mute applies');
  perform tests.eq(r.link, '/pro/verification', 'linking to Verification');
  perform tests.ok(r.body not ilike '%insurance chased%' and r.title not ilike '%insurance chased%', 'it never repeats the internal note');
  perform tests.ok(r.body ilike '%recorded%', 'and says that document openings are recorded');
  perform tests.eq((select count(*) from public.notifications where event = 'vendor_onboarded' and user_id = crew_u), 0::bigint, 'a cleaner is not told');

  perform tests.as_user(admin_u);
  perform public.admin_set_vendor_onboarded(vend, true, 'Changed note');
  perform tests.as_su();
  perform tests.eq((select count(*) from public.notifications where event = 'vendor_onboarded' and user_id = vend_u), 1::bigint, 'saving the note again does not tell it again');
end $$;
