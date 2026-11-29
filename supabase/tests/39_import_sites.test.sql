-- Importing an Enterprise's sites: who may, what is checked, all or nothing.
do $$
declare
  f jsonb; ent uuid; owner uuid; approver uuid := tests.mk_user('is-approver'); viewer uuid := tests.mk_user('is-viewer'); outsider uuid := tests.mk_user('is-outsider');
  vendor_u uuid; admin_u uuid; rows jsonb; r record; n bigint; before_n bigint;
  ok_row jsonb := jsonb_build_object('line', 2, 'name', 'Imported Gym North', 'address_line1', '1 High St', 'town', 'Colchester', 'postcode', 'co1  1aa', 'lat', 51.8892, 'lng', 0.9042, 'access_notes', 'Key safe 1234', 'geofence_m', '200');
begin
  f := tests.book_job('enterprise', array['mon','tue','wed','thu','fri','sat','sun'], '09:00');
  ent := (f ->> 'buyer_org')::uuid; owner := (f ->> 'buyer')::uuid; vendor_u := (f ->> 'vendor')::uuid; admin_u := (f ->> 'admin')::uuid;
  insert into public.memberships values (ent, approver, 'approver'), (ent, viewer, 'viewer');
  select count(*) into before_n from public.sites where org_id = ent;
  rows := jsonb_build_array(ok_row, jsonb_build_object('line', 3, 'name', 'Imported Gym South', 'postcode', 'IP1 1AA', 'lat', 52.05, 'lng', 1.15));

  -- Who may.
  perform tests.as_user(viewer);
  perform tests.throws(format('select * from public.import_sites(%L, %L::jsonb)', ent, rows), '%owner or approvers%', 'a viewer cannot import');
  perform tests.as_user(vendor_u);
  perform tests.throws(format('select * from public.import_sites(%L, %L::jsonb)', ent, rows), '%owner or approvers%', 'nor the vendor');
  perform tests.as_user(outsider);
  perform tests.throws(format('select * from public.import_sites(%L, %L::jsonb)', ent, rows), '%owner or approvers%', 'nor a stranger');
  perform tests.as_anon();
  perform tests.throws(format('select * from public.import_sites(%L, %L::jsonb)', ent, rows), '%denied%', 'nor a signed-out visitor');

  -- Check first, then save.
  perform tests.as_user(owner);
  perform tests.eq((select count(*) from public.import_sites(ent, rows, true) where ok), 2::bigint, 'a check-only run passes both rows');
  perform tests.as_su(); perform tests.eq((select count(*) from public.sites where org_id = ent), before_n, 'and saves nothing');
  perform tests.as_user(approver);
  perform tests.eq((select count(*) from public.import_sites(ent, rows, false) where ok), 2::bigint, 'an approver''s real run passes both');
  perform tests.as_su();
  perform tests.eq((select count(*) from public.sites where org_id = ent), before_n + 2, 'and saves both');
  select * into r from public.sites where org_id = ent and name = 'Imported Gym North';
  perform tests.eq(r.postcode, 'CO1 1AA', 'the postcode is tidied (upper case, one space)');
  perform tests.ok(r.lat = 51.8892 and r.lng = 0.9042 and r.geofence_m = 200 and r.town = 'Colchester' and r.access_notes = 'Key safe 1234', 'with its coordinates, on-site distance, town and access notes');
  perform tests.eq((select geofence_m from public.sites where org_id = ent and name = 'Imported Gym South'), 150, 'an empty distance means the usual 150 m');

  -- The same file again is refused rather than duplicated.
  perform tests.as_user(owner);
  perform tests.eq((select count(*) from public.import_sites(ent, rows, true) where not ok and message like '%already have a site%'), 2::bigint, 'importing the same sites again is refused for each');
  perform public.import_sites(ent, rows, false);
  perform tests.as_su(); perform tests.eq((select count(*) from public.sites where org_id = ent), before_n + 2, 'and nothing was added');

  -- One wrong row stops the file, and says which.
  rows := jsonb_build_array(
    jsonb_build_object('line', 2, 'name', 'Good Site', 'postcode', 'CB1 1AA', 'lat', 52.2, 'lng', 0.12),
    jsonb_build_object('line', 3, 'name', '', 'postcode', 'CB1 1AB', 'lat', 52.2, 'lng', 0.12),
    jsonb_build_object('line', 4, 'name', 'No Postcode', 'postcode', '', 'lat', 52.2, 'lng', 0.12),
    jsonb_build_object('line', 5, 'name', 'Lost Postcode', 'postcode', 'ZZ9 9ZZ'),
    jsonb_build_object('line', 6, 'name', 'Far Away', 'postcode', 'CB1 1AC', 'lat', 152, 'lng', 0.12),
    jsonb_build_object('line', 7, 'name', 'Bad Distance', 'postcode', 'CB1 1AD', 'lat', 52.2, 'lng', 0.12, 'geofence_m', '5'),
    jsonb_build_object('line', 8, 'name', 'Odd Distance', 'postcode', 'CB1 1AE', 'lat', 52.2, 'lng', 0.12, 'geofence_m', 'lots'),
    jsonb_build_object('line', 9, 'name', 'Good Site', 'postcode', 'cb1 1aa', 'lat', 52.2, 'lng', 0.12),
    jsonb_build_object('line', 10, 'name', 'Notes', 'postcode', 'CB1 1AF', 'lat', 52.2, 'lng', 0.12, 'access_notes', repeat('x', 501)));
  perform tests.as_user(owner);
  perform tests.eq((select count(*) from public.import_sites(ent, rows, false) where ok), 1::bigint, 'only the good row passes');
  select * into r from public.import_sites(ent, rows, true) where line = 3; perform tests.ok(not r.ok and r.message like '%needs a name%', 'a missing name is explained');
  select * into r from public.import_sites(ent, rows, true) where line = 4; perform tests.ok(not r.ok and r.message like '%needs a postcode%', 'a missing postcode is explained');
  select * into r from public.import_sites(ent, rows, true) where line = 5; perform tests.ok(not r.ok and r.message like '%Could not place the postcode "ZZ9 9ZZ"%', 'a postcode that could not be placed is named');
  select * into r from public.import_sites(ent, rows, true) where line = 6; perform tests.ok(not r.ok and r.message like '%Could not place%', 'coordinates that cannot exist are refused');
  select * into r from public.import_sites(ent, rows, true) where line = 7; perform tests.ok(not r.ok and r.message like '%25 to 2000%', 'an on-site distance of 5 m is refused');
  select * into r from public.import_sites(ent, rows, true) where line = 8; perform tests.ok(not r.ok and r.message like '%25 to 2000%', 'and one that is not a number');
  select * into r from public.import_sites(ent, rows, true) where line = 9; perform tests.ok(not r.ok and r.message like '%repeated in the file%', 'a site repeated in the file is caught, whatever the case');
  select * into r from public.import_sites(ent, rows, true) where line = 10; perform tests.ok(not r.ok and r.message like '%access notes are too long%', 'over-long access notes are refused');
  perform tests.as_su(); perform tests.eq((select count(*) from public.sites where org_id = ent), before_n + 2, 'and the good row was not saved either: all or nothing');

  -- Limits and the wrong kind of organisation.
  perform tests.as_user(owner);
  perform tests.throws(format('select * from public.import_sites(%L, ''[]''::jsonb)', ent), '%no rows%', 'an empty file is refused');
  perform tests.throws(format('select * from public.import_sites(%L, (select jsonb_agg(jsonb_build_object(''line'', g)) from generate_series(1, 201) g))', ent), '%at most 200%', 'and one over 200 rows');
  perform tests.as_user(admin_u);
  perform tests.throws(format('select * from public.import_sites(%L, %L::jsonb)', (f ->> 'vendor_org'), jsonb_build_array(ok_row)), '%not an Enterprise%', 'a vendor is not an Enterprise');
  perform tests.eq((select count(*) from public.import_sites(ent, jsonb_build_array(jsonb_set(ok_row, '{name}', '"Duly Added"')), true) where ok), 1::bigint, 'Duly staff may check an import for an Enterprise');
  perform tests.as_su();
end $$;
