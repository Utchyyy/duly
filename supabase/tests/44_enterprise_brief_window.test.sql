-- An Enterprise's visit length is its start-to-end window, not the sum of timed areas.

create function pg_temp.email_of(u uuid) returns text language sql security definer as $f$ select email::text from auth.users where id = u $f$;

do $$
declare
  owner1 uuid := tests.mk_user('ent-owner'); admin_u uuid := tests.mk_user('admin');
  duly_org uuid; ent uuid; site uuid; b uuid;
begin
  select id into duly_org from public.organisations where kind = 'platform';
  insert into public.memberships values (duly_org, admin_u, 'platform_admin');
  perform tests.as_user(admin_u);
  ent := public.admin_create_enterprise('Soft FM One', pg_temp.email_of(owner1));
  perform tests.as_user(owner1);
  insert into public.sites (org_id, name, address_line1, town, postcode, lat, lng) values (ent, 'HQ', '1 High St', 'Colchester', 'CO1 1AA', 51.89, 0.9) returning id into site;
  insert into public.briefs (buyer_org_id, site_id, title) values (ent, site, 'Facility') returning id into b;
  insert into public.brief_versions (brief_id, version, schedule) values (b, 1, '[{"name":"A","areas":[{"id":"a1","name":"X","minutes":45,"standards":[]},{"id":"a2","name":"Y","minutes":15,"standards":[]}]}]');
  perform tests.eq(private.schedule_minutes(b, 1), 60::numeric, 'with no window the minutes are the sum of the areas, as before');

  update public.brief_versions set preferred_start = '09:00', preferred_end = '11:30' where brief_id = b and version = 1;
  perform tests.eq(private.schedule_minutes(b, 1), 150::numeric, 'with a window the visit length is the window');
  update public.brief_versions set preferred_start = '22:00', preferred_end = '06:00' where brief_id = b and version = 1;
  perform tests.eq(private.schedule_minutes(b, 1), 480::numeric, 'a window past midnight counts the night');
  update public.brief_versions set schedule = '[]', summary = 'Keep the whole facility clean and safe' where brief_id = b and version = 1;
  perform tests.eq(private.schedule_minutes(b, 1), 480::numeric, 'with no areas at all the window still sets the length');

  perform tests.throws(format('update public.brief_versions set preferred_end = preferred_start where brief_id = %L and version = 1', b), '%check constraint%', 'an end equal to the start is refused');
  perform tests.throws(format('update public.brief_versions set preferred_start = null where brief_id = %L and version = 1', b), '%check constraint%', 'an end without a start is refused');
  perform tests.throws(format('update public.brief_versions set summary = repeat(''x'', 4001) where brief_id = %L and version = 1', b), '%check constraint%', 'a summary has a length limit');
end $$;
