-- The storage job's side of retention: what is due, what is never due, who may ask, and what is recorded.
create function pg_temp.due_paths(p_limit integer default 1000) returns text[] language sql security definer as $$
  select coalesce(array_agg(path order by path), '{}') from public.worker_storage_due(p_limit) $$;

do $$
declare
  f jsonb; job uuid; vend uuid; admin_u uuid; crew uuid; claim uuid; site uuid; ent uuid; owner uuid; task uuid := gen_random_uuid();
  old_photo uuid; young_photo uuid; photo_path text; young_path text; r record; n bigint; expected text[]; old_at timestamptz := now() - interval '40 months';
  other uuid := gen_random_uuid(); runs_before bigint;
begin
  f := tests.book_job('enterprise', array['mon','tue','wed','thu','fri','sat','sun'], '09:00');
  job := (f ->> 'job')::uuid; vend := (f ->> 'vendor_org')::uuid; admin_u := (f ->> 'admin')::uuid; crew := (f ->> 'crew')::uuid;
  site := (f ->> 'site')::uuid; ent := (f ->> 'buyer_org')::uuid; owner := (f ->> 'buyer')::uuid;
  perform tests.crew_completes(f);
  -- the suite shares one database: start from no files and every rule off
  delete from storage.objects; update public.data_retention_rules set enabled = false;
  select id, storage_path into old_photo, photo_path from public.evidence where job_id = job order by id limit 1;
  select id, storage_path into young_photo, young_path from public.evidence where job_id = job and id <> old_photo order by id limit 1;
  update public.evidence set taken_at = old_at where id = old_photo;
  update public.evidence set taken_at = now() - interval '2 months' where id = young_photo;
  insert into storage.objects (bucket_id, name, created_at) values ('evidence', photo_path, old_at), ('evidence', young_path, now() - interval '2 months');

  -- Switched off: nothing is due, however old.
  perform tests.eq(cardinality(pg_temp.due_paths()), 0, 'with every rule off, nothing is due');

  -- Who may ask.
  perform tests.as_user(crew);
  perform tests.throws('select * from public.worker_storage_due(10)', '%denied%', 'a cleaner cannot ask what is due');
  perform tests.throws('select public.worker_storage_finish(array[]::uuid[], 0, 0)', '%denied%', 'nor say it is done');
  perform tests.as_user(admin_u);
  perform tests.throws('select * from public.worker_storage_due(10)', '%denied%', 'nor Duly staff in the app: only the service role');
  perform tests.as_anon();
  perform tests.throws('select * from public.worker_storage_due(10)', '%denied%', 'nor a signed-out visitor');
  perform tests.as_su();

  -- The photo rule.
  perform tests.as_user(admin_u); perform public.admin_set_retention_rule('evidence_photos', 24, true); perform tests.as_su();
  perform tests.eq(pg_temp.due_paths(), array[photo_path], 'a photo older than the period is due, a younger one is not');
  select * into r from public.worker_storage_due(10);
  perform tests.ok(r.kind = 'photo' and r.id = old_photo and r.bucket = 'evidence', 'it comes with its record id and bucket');
  perform tests.as_user(admin_u);
  perform tests.eq((select due_now from public.admin_retention_report() where key = 'evidence_photos'), 1::bigint, 'and the retention report counts the same one');
  perform tests.as_su();

  -- Files nothing refers to.
  insert into public.verification_claims (org_id, kind, reference) values (vend, 'iso_9001', 'ISO-1') returning id into claim;
  update public.verification_claims set evidence_path = vend || '/' || claim || '/cert.pdf' where id = claim;
  insert into public.approval_queue (org_id, kind, status, source, created_by) values (ent, 'brief_draft', 'approved', jsonb_build_object('file_path', ent || '/draft.pdf'), owner);
  insert into public.focus_tasks (id, site_id, vendor_org_id, body, raised_by_side, pre_path) values (task, site, vend, 'x', 'enterprise', task || '/pre-1.jpg');
  insert into storage.objects (bucket_id, name, created_at) values
    ('claim-evidence', vend || '/' || claim || '/cert.pdf', old_at),          -- the claim still points at it
    ('claim-evidence', vend || '/' || other || '/gone.pdf', old_at),          -- orphan: its claim is gone
    ('claim-evidence', vend || '/' || other || '/young.pdf', now()),          -- not old enough to be an orphan yet
    ('brief-sources', ent || '/draft.pdf', old_at),                          -- a draft still points at it
    ('brief-sources', ent || '/old-draft.pdf', old_at),                      -- orphan: its draft source was cleared
    ('focus-evidence', task || '/pre-1.jpg', old_at),                        -- the task still points at it
    ('focus-evidence', task || '/pre-0.jpg', old_at),                        -- orphan: a replaced photo
    ('evidence', other || '/area/gone.jpg', old_at);                         -- orphan: its record is gone
  perform tests.eq(pg_temp.due_paths(), array[photo_path], 'with the orphan rule off, files nothing refers to are left alone');
  perform tests.as_user(admin_u); perform public.admin_set_retention_rule('orphan_files', 1, true); perform tests.as_su();
  expected := array[photo_path, vend || '/' || other || '/gone.jpg', ent || '/old-draft.pdf', task || '/pre-0.jpg', other || '/area/gone.jpg'];
  expected := array[photo_path, vend || '/' || other || '/gone.pdf', ent || '/old-draft.pdf', task || '/pre-0.jpg', other || '/area/gone.jpg'];
  perform tests.eq((select array_agg(x order by x) from unnest(expected) x), pg_temp.due_paths(), 'with it on, exactly the old photo and the four orphans are due: not a referenced file, not a young one');
  perform tests.eq((select count(*) from public.worker_storage_due(1000) where kind = 'orphan' and id is null), 4::bigint, 'the orphans are marked as such, with no record id');
  perform tests.eq((select count(*) from public.worker_storage_due(2)), 2::bigint, 'the job can ask for a few at a time');
  perform tests.as_user(admin_u);
  perform tests.eq((select due_now from public.admin_retention_report() where key = 'orphan_files'), 4::bigint, 'the report counts four orphans');
  perform tests.as_su();

  -- Saying what was removed.
  select count(*) into runs_before from public.data_retention_runs;
  perform public.worker_storage_finish(array[old_photo, young_photo], 4, 1);
  perform tests.ok((select file_removed_at is not null from public.evidence where id = old_photo), 'the old photo is marked removed, its record stays');
  perform tests.ok((select file_removed_at is null from public.evidence where id = young_photo), 'a photo that is not old enough is never marked, whatever the job says');
  perform tests.eq((select rows_affected from public.data_retention_runs where rule_key = 'evidence_photos' and action = 'delete_files' order by id desc limit 1), 1, 'the photo removal is logged');
  perform tests.eq((select rows_affected from public.data_retention_runs where rule_key = 'orphan_files' and action = 'delete_files' order by id desc limit 1), 4, 'and the orphan removal');
  perform tests.ok(exists (select 1 from public.data_retention_runs where rule_key = 'storage_job' and note like '1 file(s) could not be removed%'), 'and a failure is noted for the next run');
  perform tests.eq((select count(*) from public.data_retention_runs), runs_before + 3, 'three log lines in all');
  perform tests.as_user(admin_u);
  perform tests.ok((select last_rows = 1 and last_run_at is not null from public.admin_retention_report() where key = 'evidence_photos'), 'the report shows the photo rule''s last run');
  perform tests.eq((select due_now from public.admin_retention_report() where key = 'evidence_photos'), 0::bigint, 'and no photo is due now');
  perform tests.as_su();
  perform public.worker_storage_finish(array[old_photo], 0, 0);
  perform tests.eq((select count(*) from public.data_retention_runs), runs_before + 3, 'saying it again records nothing more');
  -- the job removes the files; then nothing is left to do
  delete from storage.objects where name = any (array[photo_path, vend || '/' || other || '/gone.pdf', ent || '/old-draft.pdf', task || '/pre-0.jpg', other || '/area/gone.jpg']);
  perform tests.eq(cardinality(pg_temp.due_paths()), 0, 'once the files are gone nothing is due');
  perform tests.ok((select count(*) from storage.objects) = 5, 'and the referenced files and the young one were never touched');

  -- A rule that is off cannot be used to mark photos.
  update public.evidence set taken_at = old_at where id = young_photo;
  update public.data_retention_rules set enabled = false where key = 'evidence_photos';
  perform public.worker_storage_finish(array[young_photo], 0, 0);
  perform tests.ok((select file_removed_at is null from public.evidence where id = young_photo), 'with the photo rule off, a photo cannot be marked removed');
  update public.data_retention_rules set enabled = true where key = 'evidence_photos';

  -- The daily database scan leaves these rules to the job.
  perform tests.eq((select action from public.data_retention_rules where key = 'orphan_files'), 'delete_files', 'the orphan rule is a delete-files rule');
  perform private.apply_retention();
  perform tests.ok((select file_removed_at is null from public.evidence where id = young_photo), 'the daily scan does not mark photos either');
  perform tests.eq((select count(*) from public.evidence where id in (old_photo, young_photo)), 2::bigint, 'and removes no record');
  update public.data_retention_rules set enabled = false;
end $$;
