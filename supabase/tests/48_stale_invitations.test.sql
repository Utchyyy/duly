-- Unused invitations expire under a retention rule that starts off.
create function pg_temp.email_of(u uuid) returns text language sql security definer as $$ select email::text from auth.users where id = u $$;

do $$
declare
  admin_u uuid := tests.mk_user('admin'); owner1 uuid := tests.mk_user('ent-owner'); plain uuid := tests.mk_user('plain');
  duly_org uuid; ent uuid; r record; n bigint;
begin
  select id into duly_org from public.organisations where kind = 'platform';
  insert into public.memberships values (duly_org, admin_u, 'platform_admin');
  perform tests.as_user(admin_u);
  ent := public.admin_create_enterprise('Soft FM One', pg_temp.email_of(owner1));
  perform tests.as_su();
  insert into public.org_invites (org_id, email, role, created_at) values
    (ent, 'old.one@example.com', 'viewer', now() - interval '14 months'),
    (ent, 'old.two@example.com', 'approver', now() - interval '13 months'),
    (ent, 'recent@example.com', 'viewer', now() - interval '2 months');

  select * into r from public.data_retention_rules where key = 'stale_invitations';
  perform tests.ok(r.key is not null, 'the rule exists');
  perform tests.eq(r.action, 'delete', 'it deletes');
  perform tests.eq(r.months, 12, 'after twelve months');
  perform tests.ok(not r.enabled, 'and starts switched off');

  -- Off: the scan does nothing to invitations, and the report says what it would do.
  update public.data_retention_rules set enabled = false where key = 'stale_invitations';
  perform private.apply_retention();
  perform tests.eq((select count(*)::int from public.org_invites where org_id = ent), 3, 'while it is off nothing is deleted');
  perform tests.as_user(plain);
  perform tests.throws('select * from public.admin_retention_report()', '%Only Duly staff%', 'only Duly staff see the report');
  perform tests.as_user(admin_u);
  select * into r from public.admin_retention_report() where key = 'stale_invitations';
  perform tests.eq(r.due_now, 2::bigint, 'the report counts the two that are old enough');

  -- On: only the old ones go.
  perform public.admin_set_retention_rule('stale_invitations', 12, true);
  perform tests.as_su();
  perform private.apply_retention();
  perform tests.eq((select count(*)::int from public.org_invites where org_id = ent and email like 'old.%'), 0, 'switched on, the two old invitations are deleted');
  perform tests.eq((select count(*)::int from public.org_invites where org_id = ent and email = 'recent@example.com'), 1, 'and the recent one is kept');
  select rows_affected into n from public.data_retention_runs where rule_key = 'stale_invitations' order by id desc limit 1;
  perform tests.eq(n, 2::bigint, 'the run is logged with how many it removed');
  perform tests.eq((select count(*)::int from public.memberships where org_id = ent), 1, 'no membership is touched');

  -- A shorter period reaches the recent one too; the period is bounded like every rule.
  perform tests.as_user(admin_u);
  perform tests.throws($q$select public.admin_set_retention_rule('stale_invitations', 0, true)$q$, '%between 1 and 240%', 'the period must be at least a month');
  perform public.admin_set_retention_rule('stale_invitations', 1, true);
  perform tests.as_su();
  perform private.apply_retention();
  perform tests.eq((select count(*)::int from public.org_invites where org_id = ent), 0, 'at one month the recent one goes as well');
  update public.data_retention_rules set enabled = false, months = 12 where key = 'stale_invitations';
end $$;
