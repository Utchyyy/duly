-- Removing files from storage: old photos, and files nothing refers to any more.
--
-- Supabase refuses SQL deletes from its storage tables, so removing a file needs a server job with the service role (`POST /api/retention/storage`,
-- run daily by .github/workflows/retention-storage.yml). The DATABASE still decides what is due, from the same retention rules Duly staff switch on
-- and off in Admin → Data retention, so the job can never remove anything a rule has not authorised:
--   * `evidence_photos` (was report-only; now action `delete_files`): the file of a photo older than the period is removed and the evidence row is kept,
--     marked `file_removed_at`, so the visit's record still shows that there was a photo and when it was taken (the screens say it was removed).
--   * `orphan_files` (new, off): a file in a private bucket that no row refers to any more for longer than the period: a claim document whose claim
--     was deleted, a brief source document after its draft's source was cleared, a replaced focus photo, a photo whose visit is gone. A file is only
--     an orphan after a month by default, so one uploaded a moment before its row is saved is never taken.
-- Both rules are seeded OFF like the others. The daily database scan skips `delete_files` rules (the server job does them) and logs what the job did.

alter table public.evidence add column file_removed_at timestamptz;

alter table public.data_retention_rules drop constraint data_retention_rules_action_check;
alter table public.data_retention_rules add constraint data_retention_rules_action_check check (action in ('delete', 'clear', 'report', 'delete_files'));
update public.data_retention_rules
   set action = 'delete_files',
       description = 'Remove the photo file once it is older than this. The visit keeps its record that there was a photo and when it was taken, and the screens say it was removed.',
       basis = 'Photos are the record of the work and are kept as long as an Enterprise may need them for a review or dispute; this period is a proposal to agree with Enterprises.'
 where key = 'evidence_photos';
insert into public.data_retention_rules (key, title, description, action, months, basis) values
  ('orphan_files', 'Files nothing refers to', 'Remove a file in storage that no record refers to any more, once it has been like that for this long: a claim document whose claim was deleted, a brief source document after its draft was cleared, a replaced photo.', 'delete_files', 1,
   'When a record is deleted or cleared its file stays behind in storage. After a month with nothing pointing at it a file has no purpose, and this is what makes the other retention rules reach the files.');

-- Files in the private buckets that no row refers to, and are older than p_months.
create function private.orphan_files(p_months integer)
returns table (bucket text, path text)
language sql stable security definer set search_path = ''
as $$
  select o.bucket_id::text, o.name::text
    from storage.objects o
   where o.created_at < now() - make_interval(months => p_months)
     and ((o.bucket_id = 'evidence' and not exists (select 1 from public.evidence e where e.storage_path = o.name))
       or (o.bucket_id = 'claim-evidence' and not exists (select 1 from public.verification_claims c where c.evidence_path = o.name))
       or (o.bucket_id = 'focus-evidence' and not exists (select 1 from public.focus_tasks f where f.pre_path = o.name or f.post_path = o.name))
       or (o.bucket_id = 'brief-sources' and not exists (select 1 from public.approval_queue q where q.source ->> 'file_path' = o.name)));
$$;

create or replace function private.retention_due(p_key text, p_months integer)
returns bigint language plpgsql stable security definer set search_path = ''
as $$
declare v_cut timestamptz := now() - make_interval(months => p_months); n bigint;
begin
  case p_key
    when 'notifications_old' then
      select count(*) into n from public.notifications where created_at < v_cut;
    when 'job_event_locations' then
      select count(*) into n from public.job_events where at < v_cut and (lat is not null or lng is not null);
    when 'evidence_locations' then
      select count(*) into n from public.evidence where taken_at < v_cut and (lat is not null or lng is not null);
    when 'ai_draft_sources' then
      select count(*) into n from public.approval_queue where status <> 'pending' and created_at < v_cut and source <> '{}'::jsonb;
    when 'dbs_application_forms' then
      select count(*) into n from public.dbs_applications
       where status in ('cleared', 'not_cleared', 'withdrawn') and created_at < v_cut
         and (form_data <> '{}'::jsonb or admin_notes is not null or certificate_reference is not null or update_service_id is not null);
    when 'personal_claims' then
      select count(*) into n from public.verification_claims
       where subject_user_id is not null and created_at < v_cut
         and (status in ('rejected', 'expired') or (valid_until is not null and valid_until < v_cut::date));
    when 'evidence_photos' then
      select count(*) into n from public.evidence where coalesce(taken_at, created_at) < v_cut and file_removed_at is null;
    when 'orphan_files' then
      select count(*) into n from private.orphan_files(p_months);
    when 'audit_log' then
      select count(*) into n from public.audit_log where at < v_cut and at < now() - interval '6 years';
    else
      n := 0;
  end case;
  return n;
end;
$$;

create or replace function private.apply_retention()
returns bigint language plpgsql security definer set search_path = ''
as $$
declare r record; v_rows bigint; v_total bigint := 0;
begin
  for r in select * from public.data_retention_rules where enabled and action not in ('report', 'delete_files') order by key loop
    begin
      v_rows := private.retention_apply(r.key, r.months);
      v_total := v_total + v_rows;
      if v_rows > 0 then
        insert into public.data_retention_runs (rule_key, action, rows_affected) values (r.key, r.action, v_rows);
      end if;
    exception when others then
      insert into public.data_retention_runs (rule_key, action, rows_affected, note) values (r.key, r.action, 0, left('failed: ' || sqlerrm, 300));
      raise warning 'retention rule % failed: %', r.key, sqlerrm;
    end;
  end loop;
  return v_total;
end;
$$;

-- What the storage job should remove now: only for rules that are switched on. kind is 'photo' (with its evidence id) or 'orphan'.
create function private.storage_due(p_limit integer)
returns table (kind text, id uuid, bucket text, path text)
language plpgsql stable security definer set search_path = ''
as $$
declare r public.data_retention_rules; v_left integer := greatest(p_limit, 0); n integer;
begin
  select * into r from public.data_retention_rules where key = 'evidence_photos' and enabled and action = 'delete_files';
  if found and v_left > 0 then
    return query select 'photo'::text, e.id, 'evidence'::text, e.storage_path::text from public.evidence e
      where e.file_removed_at is null and coalesce(e.taken_at, e.created_at) < now() - make_interval(months => r.months)
      order by coalesce(e.taken_at, e.created_at), e.id limit v_left;
    get diagnostics n = row_count;
    v_left := v_left - n;
  end if;
  select * into r from public.data_retention_rules where key = 'orphan_files' and enabled and action = 'delete_files';
  if found and v_left > 0 then
    return query select 'orphan'::text, null::uuid, f.bucket, f.path from private.orphan_files(r.months) f order by f.bucket, f.path limit v_left;
  end if;
end;
$$;

-- For the storage job only (service role): up to p_limit files due for removal (at most 1000).
create function public.worker_storage_due(p_limit integer default 500)
returns table (kind text, id uuid, bucket text, path text)
language sql stable security definer set search_path = ''
as $$
  select * from private.storage_due(least(greatest(coalesce(p_limit, 500), 1), 1000));
$$;

-- For the storage job only: say what it removed. Photos are marked removed only if a rule still authorises it, so a wrong call cannot hide a photo.
create function public.worker_storage_finish(p_photo_ids uuid[], p_orphans integer, p_failed integer)
returns void language plpgsql security definer set search_path = ''
as $$
declare r public.data_retention_rules; n integer := 0;
begin
  select * into r from public.data_retention_rules where key = 'evidence_photos' and enabled and action = 'delete_files';
  if found and cardinality(coalesce(p_photo_ids, '{}')) > 0 then
    update public.evidence set file_removed_at = now()
     where id = any (p_photo_ids) and file_removed_at is null and coalesce(taken_at, created_at) < now() - make_interval(months => r.months);
    get diagnostics n = row_count;
  end if;
  if n > 0 then insert into public.data_retention_runs (rule_key, action, rows_affected) values ('evidence_photos', 'delete_files', n); end if;
  if coalesce(p_orphans, 0) > 0 and exists (select 1 from public.data_retention_rules where key = 'orphan_files' and enabled and action = 'delete_files') then
    insert into public.data_retention_runs (rule_key, action, rows_affected) values ('orphan_files', 'delete_files', p_orphans);
  end if;
  if coalesce(p_failed, 0) > 0 then
    insert into public.data_retention_runs (rule_key, action, rows_affected, note) values ('storage_job', 'delete_files', 0, left(p_failed || ' file(s) could not be removed and will be tried again', 300));
  end if;
end;
$$;

revoke execute on function private.orphan_files(integer), private.storage_due(integer) from public, anon, authenticated;
revoke execute on function public.worker_storage_due(integer), public.worker_storage_finish(uuid[], integer, integer) from public, anon, authenticated;
grant execute on function public.worker_storage_due(integer), public.worker_storage_finish(uuid[], integer, integer) to service_role;
