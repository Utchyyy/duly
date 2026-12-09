-- Older Enterprise drafts with timed areas are folded into a summary; locked briefs and other buyers' briefs are left alone.
create function pg_temp.email_of(u uuid) returns text language sql security definer as $$ select email::text from auth.users where id = u $$;

do $$
declare
  admin_u uuid := tests.mk_user('admin'); owner1 uuid := tests.mk_user('ent-owner'); other_u uuid := tests.mk_user('other-owner');
  duly_org uuid; ent uuid; sme uuid; site uuid; site2 uuid; b_old uuid; b_has uuid; b_locked uuid; b_sme uuid; v record; n integer;
  areas jsonb := '[{"name":"Clinical","areas":[{"id":"a1","name":"Surgery","minutes":60,"standards":[{"id":"s1","text":"Floors clean"},{"id":"s2","text":"Surfaces wiped"}]},{"id":"a2","name":"Reception","minutes":30,"standards":[]}]}]';
begin
  select id into duly_org from public.organisations where kind = 'platform';
  insert into public.memberships values (duly_org, admin_u, 'platform_admin');
  perform tests.as_user(admin_u);
  ent := public.admin_create_enterprise('Soft FM One', pg_temp.email_of(owner1));
  perform tests.as_user(other_u);
  sme := public.create_buyer_org('Small Co', 'sme');
  perform tests.as_su();
  insert into public.sites (org_id, name, address_line1, town, postcode, lat, lng) values (ent, 'HQ', '1 High St', 'Colchester', 'CO1 1AA', 51.89, 0.9) returning id into site;
  insert into public.sites (org_id, name, address_line1, town, postcode, lat, lng) values (sme, 'Shop', '2 High St', 'Colchester', 'CO1 1AB', 51.89, 0.9) returning id into site2;
  insert into public.briefs (buyer_org_id, site_id, title) values (ent, site, 'Old draft') returning id into b_old;
  insert into public.briefs (buyer_org_id, site_id, title) values (ent, site, 'Has summary') returning id into b_has;
  insert into public.briefs (buyer_org_id, site_id, title) values (ent, site, 'Locked') returning id into b_locked;
  insert into public.briefs (buyer_org_id, site_id, title) values (sme, site2, 'Shop') returning id into b_sme;
  insert into public.brief_versions (brief_id, version, schedule) values (b_old, 1, areas), (b_sme, 1, areas);
  insert into public.brief_versions (brief_id, version, schedule, summary) values (b_has, 1, areas, 'Keep it spotless');
  insert into public.brief_versions (brief_id, version, schedule, summary, preferred_days, preferred_start, preferred_end)
    values (b_locked, 1, areas, 'Done', array['mon'], '06:00', '09:00');
  update public.brief_versions set locked_at = now() where brief_id = b_locked;

  perform tests.eq(private.schedule_summary(areas), E'Clinical: Surgery (Floors clean; Surfaces wiped)\nClinical: Reception', 'the summary lists each area with its standards, and no minutes');
  perform tests.eq(private.schedule_summary('[]'), '', 'an empty schedule gives an empty summary');

  n := private.fold_legacy_enterprise_drafts();
  perform tests.eq(n, 2, 'two unlocked Enterprise drafts were folded');
  select * into v from public.brief_versions where brief_id = b_old;
  perform tests.eq(v.schedule, '[]'::jsonb, 'an old draft no longer carries timed areas');
  perform tests.eq(v.summary, E'Clinical: Surgery (Floors clean; Surfaces wiped)\nClinical: Reception', 'its areas are in the summary instead');
  select * into v from public.brief_versions where brief_id = b_has;
  perform tests.ok(v.summary like 'Keep it spotless%' and v.summary like '%Areas from the earlier draft:%Surgery%', 'a draft that already had a summary keeps it and gains the areas below it');
  perform tests.eq(v.schedule, '[]'::jsonb, 'and its schedule is emptied');
  select * into v from public.brief_versions where brief_id = b_locked;
  perform tests.ok(jsonb_array_length(v.schedule) = 1 and v.summary = 'Done', 'a locked brief is left exactly as it was');
  select * into v from public.brief_versions where brief_id = b_sme;
  perform tests.ok(jsonb_array_length(v.schedule) = 1 and v.summary is null, 'another buyer''s brief is not touched');
  perform tests.eq(private.fold_legacy_enterprise_drafts(), 0, 'running it again changes nothing');
end $$;
