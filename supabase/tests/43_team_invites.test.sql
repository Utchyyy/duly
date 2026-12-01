-- Adding a team member who has not signed in yet: the invitation waits and becomes the membership at first sign-in.

create function pg_temp.email_of(u uuid) returns text language sql security definer as $$ select email::text from auth.users where id = u $$;

do $$
declare
  admin_u uuid := tests.mk_user('admin'); vend_u uuid := tests.mk_user('vendor-admin'); owner1 uuid := tests.mk_user('ent1-owner');
  dispatcher uuid := tests.mk_user('dispatcher'); stranger uuid := tests.mk_user('stranger'); existing uuid := tests.mk_user('existing-crew');
  duly_org uuid; vend uuid; vend2 uuid; ent1 uuid; r uuid; inv uuid;
begin
  select id into duly_org from public.organisations where kind = 'platform';
  insert into public.memberships values (duly_org, admin_u, 'platform_admin');
  perform tests.as_user(admin_u);
  vend := public.admin_create_vendor('Vendor Co', pg_temp.email_of(vend_u));
  vend2 := public.admin_create_vendor('Other Vendor', 'other.admin@example.com');
  ent1 := public.admin_create_enterprise('Soft FM One', pg_temp.email_of(owner1));
  perform tests.as_su();
  insert into public.memberships values (vend, dispatcher, 'dispatcher');

  -- The vendor admin adds people.
  perform tests.as_user(vend_u);
  r := public.add_member(pg_temp.email_of(existing), vend, 'operative');
  perform tests.ok(r is not null, 'someone with an account is added at once');
  r := public.add_member('New.Crew@Example.com', vend, 'operative');
  perform tests.ok(r is null, 'someone without one is invited instead of refused');
  perform public.add_member('new.crew@example.com', vend, 'operative');
  perform tests.eq((select count(*)::int from public.org_invites where org_id = vend and email = 'new.crew@example.com'), 1, 'asking twice leaves one invitation, email in lower case');
  perform tests.throws(format('select public.add_member(%L, %L, ''operative'')', 'not-an-email', vend), '%valid email%', 'a bad email is refused');
  perform tests.throws(format('select public.add_member(%L, %L, ''platform_admin'')', 'x@example.com', vend), '%Only Duly staff%', 'a vendor admin cannot invite Duly staff');
  perform tests.eq((select count(*)::int from public.org_invites where org_id = vend), 1, 'the vendor admin sees its waiting invitations');

  -- Permissions are as for an existing account.
  perform tests.as_user(dispatcher);
  perform tests.throws(format('select public.add_member(%L, %L, ''operative'')', 'a@example.com', vend), '%company admin%', 'a dispatcher cannot invite');
  perform tests.eq((select count(*)::int from public.org_invites), 0, 'nor see invitations');
  perform tests.as_user(owner1);
  perform tests.throws(format('select public.add_member(%L, %L, ''operative'')', 'a@example.com', vend), '%company admin%', 'an Enterprise owner cannot invite into a vendor');
  perform public.add_member('client.viewer@example.com', ent1, 'viewer');
  perform tests.eq((select count(*)::int from public.org_invites where org_id = ent1), 1, 'an owner can invite into its own organisation');

  -- Others see none of it and cannot withdraw it.
  perform tests.as_su();
  select id into inv from public.org_invites where org_id = vend;
  perform tests.as_user(stranger);
  perform tests.eq((select count(*)::int from public.org_invites), 0, 'a stranger sees no invitations');
  perform tests.throws(format('select public.cancel_org_invite(%L)', inv), '%admin can withdraw%', 'and cannot withdraw one');
  perform tests.as_user(owner1);
  perform tests.throws(format('select public.cancel_org_invite(%L)', inv), '%admin can withdraw%', 'nor can another organisation''s owner');

  -- Claimed at first sign-in, with the invited role, in the invited organisation only.
  perform tests.as_su();
  insert into auth.users (email) values ('NEW.CREW@example.com'), ('client.viewer@example.com');
  perform tests.eq((select m.role::text from public.memberships m join auth.users u on u.id = m.user_id where m.org_id = vend and lower(u.email) = 'new.crew@example.com'), 'operative', 'the invited cleaner joins the vendor as an operative at first sign-in');
  perform tests.eq((select m.role::text from public.memberships m join auth.users u on u.id = m.user_id where m.org_id = ent1 and u.email = 'client.viewer@example.com'), 'viewer', 'the invited viewer joins the Enterprise as a viewer');
  perform tests.eq((select count(*)::int from public.memberships m join auth.users u on u.id = m.user_id where m.org_id = vend2 and lower(u.email) in ('new.crew@example.com', 'client.viewer@example.com')), 0, 'and neither appears in another organisation');
  perform tests.eq((select count(*)::int from public.org_invites where email in ('new.crew@example.com', 'client.viewer@example.com')), 0, 'the invitations are used up');

  -- The vendor admin withdraws one that was not taken up.
  perform tests.as_user(vend_u);
  perform public.add_member('later@example.com', vend, 'dispatcher');
  select id into inv from public.org_invites where email = 'later@example.com';
  perform public.cancel_org_invite(inv);
  perform tests.eq((select count(*)::int from public.org_invites where email = 'later@example.com'), 0, 'a vendor admin withdraws a waiting invitation');
  perform tests.as_su();
  insert into auth.users (email) values ('later@example.com');
  perform tests.eq((select count(*)::int from public.memberships m join auth.users u on u.id = m.user_id where u.email = 'later@example.com'), 0, 'and that person gets nothing when they do sign in');
end $$;
