-- An Enterprise opening a vendor's document is always logged, and the log cannot be skipped.
create function pg_temp.email_of(u uuid) returns text language sql security definer as $$ select email::text from auth.users where id = u $$;
create function pg_temp.readable(p text) returns bigint language sql as $$ select count(*) from storage.objects where bucket_id = 'claim-evidence' and name = p $$;

do $$
declare
  admin_u uuid := tests.mk_user('admin'); owner1 uuid := tests.mk_user('ent1-owner'); owner2 uuid := tests.mk_user('ent2-owner');
  vend_u uuid := tests.mk_user('vendor-admin'); vend2_u uuid := tests.mk_user('other-vendor-admin'); stranger uuid := tests.mk_user('stranger');
  duly_org uuid; ent1 uuid; ent2 uuid; vend uuid; vend2 uuid; iso uuid; dbs uuid; p1 text; p_dbs text; n bigint; r record;
begin
  select id into duly_org from public.organisations where kind = 'platform';
  insert into public.memberships values (duly_org, admin_u, 'platform_admin');
  perform tests.as_user(admin_u);
  ent1 := public.admin_create_enterprise('Soft FM One', pg_temp.email_of(owner1));
  ent2 := public.admin_create_enterprise('Soft FM Two', pg_temp.email_of(owner2));
  vend := public.admin_create_vendor('Vendor Co', pg_temp.email_of(vend_u));
  vend2 := public.admin_create_vendor('Second Vendor Co', pg_temp.email_of(vend2_u));
  perform public.admin_set_vendor_onboarded(vend, true, null);
  perform tests.as_user(vend_u);
  insert into public.verification_claims (org_id, kind, reference, status) values (vend, 'iso_9001', 'ISO-1', 'pending') returning id into iso;
  insert into public.verification_claims (org_id, kind, reference, status) values (vend, 'dbs', 'Enhanced', 'pending') returning id into dbs;
  p1 := vend || '/' || iso || '/cert.pdf'; p_dbs := vend || '/' || dbs || '/dbs.pdf';
  insert into storage.objects (bucket_id, name) values ('claim-evidence', p1), ('claim-evidence', p_dbs);
  update public.verification_claims set evidence_path = p1 where id = iso;
  perform tests.as_su();
  update public.verification_claims set evidence_path = p_dbs where id = dbs;

  -- Without asking first, an Enterprise's read of storage returns nothing: the log cannot be skipped.
  perform tests.as_user(owner1);
  perform tests.eq(pg_temp.readable(p1), 0::bigint, 'an Enterprise cannot read the file without it being logged');
  perform tests.eq(public.open_claim_document(p1), true, 'opening it through the logged call is allowed');
  perform tests.eq(pg_temp.readable(p1), 1::bigint, 'and then storage serves it');
  perform tests.as_su();
  select * into r from public.claim_document_opens where vendor_org_id = vend;
  perform tests.ok(r.user_id = owner1 and r.claim_id = iso and r.vendor_org_id = vend and r.enterprise_org_id = ent1 and r.path = p1, 'one row records who, which Enterprise, which claim and file');
  perform tests.ok(exists (select 1 from public.audit_log where table_name = 'claim_document_opens' and vend = any (org_ids)), 'and the audit trail has it');

  -- A second opening is a second row; a refusal logs nothing.
  perform tests.as_user(owner1);
  perform public.open_claim_document(p1);
  perform tests.throws(format('select public.open_claim_document(%L)', p_dbs), '%do not have access%', 'a DBS document is refused');
  perform tests.throws(format('select public.open_claim_document(%L)', vend || '/' || iso || '/nothing-here.pdf'), '%do not have access%', 'and so is a file no claim points at');
  perform tests.as_su();
  perform tests.eq((select count(*) from public.claim_document_opens where vendor_org_id = vend), 2::bigint, 'two openings logged, refusals not');

  -- A stranger and a signed-out visitor are refused, and log nothing.
  perform tests.as_user(stranger);
  perform tests.throws(format('select public.open_claim_document(%L)', p1), '%do not have access%', 'a stranger cannot');
  perform tests.eq(pg_temp.readable(p1), 0::bigint, 'nor read it');
  perform tests.as_anon();
  perform tests.throws(format('select public.open_claim_document(%L)', p1), '%denied%', 'a signed-out visitor cannot');
  perform tests.as_su();
  perform tests.eq((select count(*) from public.claim_document_opens where vendor_org_id = vend), 2::bigint, 'nothing more logged');

  -- The log is not writable or readable by people directly.
  perform tests.as_user(owner1);
  perform tests.throws(format('insert into public.claim_document_opens (claim_id, vendor_org_id, path) values (%L, %L, ''x'')', iso, vend), '%row-level security%', 'an Enterprise cannot write to the log');
  perform tests.eq((select count(*) from public.claim_document_opens), 0::bigint, 'nor read it');

  -- The vendor sees which Enterprise, never who.
  perform tests.as_user(vend_u);
  perform tests.eq((select count(*) from public.claim_document_opens_for(iso)), 2::bigint, 'the vendor sees two openings of the claim');
  perform tests.eq((select enterprise_name from public.claim_document_opens_for(iso) limit 1), 'Soft FM One', 'naming the Enterprise');
  perform tests.eq((select count(*) from public.claim_document_opens), 0::bigint, 'but cannot read the log table, which holds the person');
  perform tests.eq(pg_temp.readable(p1), 1::bigint, 'the vendor reads its own file without a log row');
  perform tests.as_user(vend2_u);
  perform tests.throws(format('select * from public.claim_document_opens_for(%L)', iso), '%do not have access%', 'another vendor cannot see it');
  perform tests.as_user(owner2);
  perform tests.throws(format('select * from public.claim_document_opens_for(%L)', iso), '%do not have access%', 'nor an Enterprise');

  -- Duly reads the log and opens files without it.
  perform tests.as_user(admin_u);
  perform tests.eq((select count(*) from public.claim_document_opens where vendor_org_id = vend), 2::bigint, 'Duly reads the log');
  perform tests.eq(public.open_claim_document(p1), true, 'and opens files for support');
  perform tests.as_su();
  perform tests.eq((select count(*) from public.claim_document_opens where vendor_org_id = vend), 2::bigint, 'without adding to it');

  -- Another Enterprise opens it: logged under its own name. The access lapses after two minutes.
  perform tests.as_user(owner2);
  perform public.open_claim_document(p1);
  perform tests.as_su();
  perform tests.ok(exists (select 1 from public.claim_document_opens where user_id = owner2 and enterprise_org_id = ent2), 'a second Enterprise''s opening carries its own name');
  update public.claim_document_opens set opened_at = now() - interval '5 minutes' where user_id = owner2;
  perform tests.as_user(owner2);
  perform tests.eq(pg_temp.readable(p1), 0::bigint, 'an old opening does not keep the file open');
end $$;
