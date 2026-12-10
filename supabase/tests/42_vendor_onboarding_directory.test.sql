-- Duly onboards vendors; Enterprises see them, open their company documents, review their claims and add them to their own roster.

create function pg_temp.email_of(u uuid) returns text language sql security definer as $$ select email::text from auth.users where id = u $$;
-- An Enterprise's read goes through open_claim_document, which logs it; a refusal there is a read of nothing.
create function pg_temp.files(p text) returns bigint language plpgsql as $$
begin
  begin perform public.open_claim_document(p); exception when others then null; end;
  return (select count(*) from storage.objects where bucket_id = 'claim-evidence' and name = p);
end $$;

do $$
declare
  admin_u uuid := tests.mk_user('admin'); owner1 uuid := tests.mk_user('ent1-owner'); owner2 uuid := tests.mk_user('ent2-owner');
  viewer1 uuid := tests.mk_user('ent1-viewer'); vend_u uuid := tests.mk_user('vendor-admin'); vend2_u uuid := tests.mk_user('other-vendor-admin'); stranger uuid := tests.mk_user('stranger');
  duly_org uuid; ent1 uuid; ent2 uuid; vend uuid; vend2 uuid; iso uuid; dbs uuid; p1 text; p_dbs text; r record;
begin
  select id into duly_org from public.organisations where kind = 'platform';
  insert into public.memberships values (duly_org, admin_u, 'platform_admin');
  perform tests.as_user(admin_u);
  ent1 := public.admin_create_enterprise('Soft FM One', pg_temp.email_of(owner1));
  ent2 := public.admin_create_enterprise('Soft FM Two', pg_temp.email_of(owner2));
  vend := public.admin_create_vendor('Vendor Co', pg_temp.email_of(vend_u));
  vend2 := public.admin_create_vendor('Second Vendor Co', pg_temp.email_of(vend2_u));
  perform tests.as_su();
  insert into public.memberships values (ent1, viewer1, 'viewer');
  perform tests.as_user(owner1);
  perform public.enterprise_set_requirements(ent1, array['iso_9001']::public.claim_kind[]);
  perform tests.as_user(vend_u);
  insert into public.verification_claims (org_id, kind, reference, status) values (vend, 'iso_9001', 'ISO-1', 'pending') returning id into iso;
  insert into public.verification_claims (org_id, kind, reference, status) values (vend, 'dbs', 'Enhanced', 'pending') returning id into dbs;
  perform tests.as_su();
  p1 := vend || '/' || iso || '/cert.pdf'; p_dbs := vend || '/' || dbs || '/dbs.pdf';
  perform tests.as_user(vend_u);
  insert into storage.objects (bucket_id, name) values ('claim-evidence', p1), ('claim-evidence', p_dbs);
  update public.verification_claims set evidence_path = p1 where id = iso;
  perform tests.as_su();
  update public.verification_claims set evidence_path = p_dbs where id = dbs;
  update public.verification_claims set status = 'verified' where id = iso;

  -- Not onboarded yet: nothing is shown.
  perform tests.as_user(owner1);
  perform tests.eq((select count(*)::int from public.enterprise_vendor_directory(ent1)), 0, 'a vendor Duly has not onboarded is not in the directory');
  perform tests.throws(format('select public.enterprise_join_vendor(%L, %L)', ent1, vend), '%not been onboarded%', 'and cannot be added to a roster');
  perform tests.eq(pg_temp.files(p1), 0::bigint, 'its documents are not readable by an Enterprise');
  perform tests.throws(format('select public.enterprise_review_claim(%L, %L, ''accepted'')', ent1, iso), '%not on this Enterprise%roster%', 'nor its claims reviewed');

  -- Only Duly staff onboard.
  perform tests.throws(format('select public.admin_set_vendor_onboarded(%L, true)', vend), '%Only Duly staff%', 'an Enterprise cannot onboard a vendor');
  perform tests.as_user(vend_u);
  perform tests.throws(format('select public.admin_set_vendor_onboarded(%L, true)', vend), '%Only Duly staff%', 'nor can the vendor');
  perform tests.as_user(admin_u);
  perform tests.throws(format('select public.admin_set_vendor_onboarded(%L, true)', ent1), '%not a vendor%', 'only a vendor can be onboarded');
  perform public.admin_set_vendor_onboarded(vend, true, 'Checks complete');

  -- Onboarded: every Enterprise sees it.
  perform tests.as_user(owner1);
  select * into r from public.enterprise_vendor_directory(ent1);
  perform tests.eq(r.vendor_name, 'Vendor Co', 'an onboarded vendor is in every Enterprise''s directory');
  perform tests.ok(r.roster_status is null, 'not on the roster yet');
  perform tests.eq(r.company_claims, 2, 'with its company claims counted');
  perform tests.eq(r.duly_verified_claims, 1, 'and those Duly has verified');
  perform tests.as_user(owner2);
  perform tests.eq((select count(*)::int from public.enterprise_vendor_directory(ent2)), 1, 'including an Enterprise Duly never paired with it');
  perform tests.throws(format('select * from public.enterprise_vendor_directory(%L)', ent1), '%Not allowed%', 'but not another Enterprise''s directory view');
  perform tests.eq((select count(*)::int from public.vendor_onboarding), 1, 'Enterprise members read the onboarding list');
  perform tests.as_user(stranger);
  perform tests.eq((select count(*)::int from public.vendor_onboarding), 0, 'a stranger does not');
  perform tests.as_anon();
  perform tests.eq((select count(*)::int from public.vendor_onboarding), 0, 'nor a signed-out visitor');

  -- Second-layer checks, before any roster.
  perform tests.as_user(owner1);
  perform tests.eq(pg_temp.files(p1), 1::bigint, 'the Enterprise opens an onboarded vendor''s company document');
  perform tests.eq(pg_temp.files(p_dbs), 0::bigint, 'never a DBS document');
  perform tests.eq((select state from public.enterprise_vendor_compliance(ent1) where vendor_org_id = vend), 'awaiting', 'its required claim awaits this Enterprise''s check');
  perform public.enterprise_review_claim(ent1, iso, 'accepted');
  perform tests.eq((select state from public.enterprise_vendor_compliance(ent1) where vendor_org_id = vend), 'accepted', 'the Enterprise accepts it');
  perform tests.as_user(viewer1);
  perform tests.throws(format('select public.enterprise_join_vendor(%L, %L)', ent1, vend), '%owner or approvers%', 'a viewer cannot add a vendor to the roster');
  perform tests.as_user(stranger);
  perform tests.eq(pg_temp.files(p1), 0::bigint, 'a stranger still cannot read the document');

  -- The Enterprise adds the vendor to its own roster.
  perform tests.as_user(owner1);
  perform public.enterprise_join_vendor(ent1, vend);
  perform tests.eq((select status from public.enterprise_vendors where enterprise_org_id = ent1 and vendor_org_id = vend), 'active', 'the vendor is on the roster, active, without Duly');
  perform tests.eq((select roster_status from public.enterprise_vendor_directory(ent1)), 'active', 'the directory says so');
  perform public.enterprise_set_vendor_status(ent1, vend, 'suspended');
  perform public.enterprise_join_vendor(ent1, vend);
  perform tests.eq((select status from public.enterprise_vendors where enterprise_org_id = ent1 and vendor_org_id = vend), 'suspended', 'adding again does not undo a suspension');

  -- Undoing onboarding hides it again, and the roster stays.
  perform tests.as_user(admin_u);
  perform public.admin_set_vendor_onboarded(vend, false);
  perform tests.as_user(owner2);
  perform tests.eq((select count(*)::int from public.enterprise_vendor_directory(ent2)), 0, 'a vendor Duly un-onboards leaves the directory');
  perform tests.as_user(owner1);
  perform tests.eq((select count(*)::int from public.enterprise_vendor_directory(ent1)), 0, 'even for an Enterprise with it on its roster');
  perform tests.eq(pg_temp.files(p1), 1::bigint, 'whose roster still lets it read the document');
  perform tests.as_user(vend2_u);
  perform tests.eq(pg_temp.files(p1), 0::bigint, 'another vendor never can');
end $$;
