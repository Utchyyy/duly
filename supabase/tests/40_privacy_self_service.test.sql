-- Privacy self-service: editing your profile, downloading your data, and the erasure request and its processing.
create function pg_temp.email_of(u uuid) returns text language sql security definer as $$ select email::text from auth.users where id = u $$;
create function pg_temp.exists_user(u uuid) returns boolean language sql security definer as $$ select exists (select 1 from auth.users where id = u) $$;

do $$
declare
  f jsonb; job uuid; ent uuid; vend uuid; admin_u uuid; vendor_u uuid; owner uuid; crew uuid; site uuid;
  approver uuid := tests.mk_user('pv-approver'); outsider uuid := tests.mk_user('pv-outsider'); worker uuid; j jsonb; rid uuid; rid2 uuid; crew_email text; approver_email text; n bigint; q public.erasure_requests; issue uuid;
begin
  f := tests.book_job('enterprise', array['mon','tue','wed','thu','fri','sat','sun'], '09:00');
  job := (f ->> 'job')::uuid; ent := (f ->> 'buyer_org')::uuid; vend := (f ->> 'vendor_org')::uuid; admin_u := (f ->> 'admin')::uuid;
  vendor_u := (f ->> 'vendor')::uuid; owner := (f ->> 'buyer')::uuid; crew := (f ->> 'crew')::uuid; site := (f ->> 'site')::uuid;
  insert into public.memberships values (ent, approver, 'approver');
  perform tests.crew_completes(f);
  insert into public.workers (user_id, full_name, phone) values (crew, 'Crew Person', '07123 456789') returning id into worker;
  insert into public.dbs_applications (worker_id, path, form_data) values (worker, 'new_check', '{"dob":"1990-01-01"}');
  insert into public.verification_claims (org_id, subject_user_id, kind, reference) values (vend, crew, 'dbs', 'CERT-1');
  perform tests.as_user(approver);
  insert into public.issues (job_id, kind, description) values (job, 'quality', 'Streaks on the glass') returning id into issue;
  perform tests.as_su();
  crew_email := pg_temp.email_of(crew); approver_email := pg_temp.email_of(approver);

  -- Editing your own profile.
  perform tests.as_user(crew);
  update public.profiles set full_name = 'New Name', phone = '07000 000000' where id = crew;
  perform tests.eq((select full_name from public.profiles where id = crew), 'New Name', 'a person can change their own name');
  perform tests.as_user(outsider);
  update public.profiles set full_name = 'Hijacked' where id = crew;
  perform tests.as_su(); perform tests.eq((select full_name from public.profiles where id = crew), 'New Name', 'but nobody else''s');

  -- The export.
  perform tests.as_user(crew);
  j := public.my_data_export();
  perform tests.eq(j -> 'account' ->> 'email', crew_email, 'the export has the account email');
  perform tests.eq(j -> 'profile' ->> 'full_name', 'New Name', 'the profile as just edited');
  perform tests.ok(j -> 'organisations_and_roles' @> '[{"role": "operative"}]'::jsonb, 'the organisation and role');
  perform tests.ok(jsonb_array_length(j -> 'visits_you_were_assigned') >= 1, 'the visits they were assigned to');
  perform tests.ok(jsonb_array_length(j -> 'photos_you_took') >= 1 and (j -> 'photos_you_took' -> 0 ->> 'lat') is not null, 'the photos they took, with where they were taken');
  perform tests.ok(jsonb_array_length(j -> 'areas_you_ticked') >= 1, 'the areas they ticked');
  perform tests.ok(jsonb_array_length(j -> 'notifications') >= 1, 'their notifications');
  perform tests.eq(j -> 'personal_checks' -> 0 ->> 'reference', 'CERT-1', 'their personal checks');
  perform tests.eq(j -> 'labour_exchange_profile' ->> 'full_name', 'Crew Person', 'their labour-exchange profile');
  perform tests.eq(j -> 'dbs_applications' -> 0 -> 'form_data' ->> 'dob', '1990-01-01', 'and DBS application');
  perform tests.ok(j::text not like '%' || approver_email || '%' and j::text not like '%Streaks%' and j::text not like '%' || pg_temp.email_of(owner) || '%', 'but nothing about anyone else');
  perform tests.as_user(approver);
  perform tests.ok(jsonb_array_length(public.my_data_export() -> 'problems_you_reported') = 1 and (public.my_data_export() -> 'problems_you_reported' -> 0 ->> 'description') = 'Streaks on the glass', 'the approver''s export lists the problem they reported, with what they wrote');
  perform tests.as_anon();
  perform tests.throws('select public.my_data_export()', '%denied%', 'a signed-out visitor cannot download anything');

  -- Asking for erasure.
  perform tests.as_user(crew);
  rid := public.request_erasure();
  perform tests.eq(public.request_erasure(), rid, 'asking again returns the same open request');
  perform tests.eq((select count(*) from public.erasure_requests), 1::bigint, 'and there is just one');
  perform tests.eq((select email from public.erasure_requests where id = rid), crew_email, 'it holds the email so staff know who it is, until decided');
  perform tests.as_user(outsider); perform tests.eq((select count(*) from public.erasure_requests), 0::bigint, 'nobody else can read it');
  perform tests.as_su(); perform tests.ok((select count(*) from public.notifications where event = 'erasure_requested' and link = '/admin/erasure') >= 1, 'Duly staff are told');
  perform tests.as_user(vendor_u);
  perform tests.throws('select * from public.admin_erasure_requests()', '%Only Duly staff%', 'only Duly staff see the queue');
  perform tests.throws(format('select public.admin_complete_erasure(%L)', rid), '%Only Duly staff%', 'or carry one out');
  perform tests.throws(format('select public.admin_decline_erasure(%L, ''no reason given here'')', rid), '%Only Duly staff%', 'or decline one');
  perform tests.as_user(admin_u);
  perform tests.ok((select email = crew_email and blocker is null and has_account from public.admin_erasure_requests() where id = rid), 'staff see the request, with nothing stopping it');

  -- One who cannot be erased yet: the only owner of an Enterprise with work in progress.
  perform tests.as_user(owner); rid2 := public.request_erasure();
  perform tests.as_user(admin_u);
  perform tests.ok((select blocker like '%only owner%' from public.admin_erasure_requests() where id = rid2), 'the queue says why the owner cannot be erased yet');
  perform tests.throws(format('select public.admin_complete_erasure(%L)', rid2), '%only owner%', 'and the erasure is refused');
  perform tests.ok(pg_temp.exists_user(owner), 'the account is still there');
  perform tests.throws(format('select public.admin_decline_erasure(%L, ''no'')', rid2), '%Say why%', 'declining needs a reason');
  perform public.admin_decline_erasure(rid2, 'You are the only owner of an organisation with work in progress. Add another owner and ask again.');
  perform tests.as_user(owner);
  select * into q from public.erasure_requests where id = rid2;
  perform tests.ok(q.status = 'declined' and q.decision_note like 'You are the only owner%' and q.email is null, 'the person sees it was declined and why, and the email is cleared');
  perform tests.ok(public.request_erasure() <> rid2, 'and they can ask again');
  perform public.withdraw_erasure_request();
  perform tests.eq((select count(*) from public.erasure_requests where user_id = owner and status = 'withdrawn' and email is null), 1::bigint, 'a request can be withdrawn, which clears the email too');

  -- Carrying one out.
  perform tests.as_user(admin_u);
  perform public.admin_complete_erasure(rid);
  perform tests.as_su();
  perform tests.ok(not pg_temp.exists_user(crew), 'the account is gone');
  perform tests.eq((select count(*) from public.workers where id = worker), 0::bigint, 'with the labour-exchange profile');
  perform tests.eq((select count(*) from public.dbs_applications where worker_id = worker), 0::bigint, 'and the DBS application');
  perform tests.eq((select count(*) from public.verification_claims where subject_user_id = crew or reference = 'CERT-1'), 0::bigint, 'and the personal check');
  perform tests.eq((select count(*) from public.notifications where user_id = crew), 0::bigint, 'and their notifications');
  perform tests.eq((select count(*) from public.job_assignments where user_id = crew), 0::bigint, 'and their assignments');
  perform tests.ok((select count(*) from public.evidence where job_id = job) >= 1 and (select count(*) from public.evidence where job_id = job and uploaded_by is not null) = 0, 'the photos stay as the visit''s record but no longer name them');
  perform tests.ok((select count(*) from public.plan_results where job_id = job and done = true) >= 1 and (select count(*) from public.plan_results where job_id = job and done_by is not null) = 0, 'so do the ticks');
  select * into q from public.erasure_requests where id = rid;
  perform tests.ok(q.status = 'done' and q.email is null and q.user_id is null and q.decided_by = admin_u and q.decided_at is not null, 'the request is done, holds no email and no longer points at anyone');
  perform tests.eq((select count(*) from public.audit_log where table_name = 'erasure_requests' and (changes::text like '%' || crew_email || '%' or summary like '%' || crew_email || '%')), 0::bigint, 'the audit trail never held the email');
  perform tests.ok((select count(*) from public.audit_log where table_name = 'erasure_requests') >= 2, 'but does record that the request was made and carried out');
  perform tests.as_user(admin_u);
  perform tests.throws(format('select public.admin_complete_erasure(%L)', rid), '%not waiting%', 'it cannot be carried out twice');

  -- Someone who reported a problem can be erased: the problem stays, without their name.
  perform tests.as_user(approver); rid := public.request_erasure();
  perform tests.as_user(admin_u); perform public.admin_complete_erasure(rid);
  perform tests.as_su();
  perform tests.ok(not pg_temp.exists_user(approver), 'the approver''s account is gone');
  perform tests.ok(exists (select 1 from public.issues where id = issue and raised_by is null and description = 'Streaks on the glass'), 'the problem they reported is still there, no longer naming them');

  -- Duly staff accounts are not erased this way.
  perform tests.as_user(admin_u); rid := public.request_erasure();
  perform tests.throws(format('select public.admin_complete_erasure(%L)', rid), '%Duly staff account%', 'a Duly staff account cannot be erased through the queue');
  perform tests.as_su();
end $$;
