-- Waiting invitations expire.
--
-- An invitation (`org_invites`: an email address and the role it was invited to) is used up when that email first has an account. One nobody
-- takes up used to stay for ever. A new retention rule, `stale_invitations`, deletes invitations still unused after a period (proposed 12 months).
-- Like every other rule it is seeded OFF: nothing is deleted until Duly staff switch it on in Admin → Data retention, where it appears with the
-- count it would act on. The daily scan applies it in batches, and an invitation that is deleted can simply be made again.

insert into public.data_retention_rules (key, title, description, action, months, basis) values
  ('stale_invitations', 'Unused invitations', 'Delete an invitation (an email address and the role someone was invited to) that nobody has used within this long. A person who is invited again later gets a fresh one.', 'delete', 12,
   'An invitation holds an email address for someone with no account, and an unused one has no continuing purpose. It is used up when the person first signs in, or withdrawn by the organisation''s administrator or Duly.')
on conflict (key) do nothing;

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
    when 'stale_invitations' then
      select count(*) into n from public.org_invites where created_at < v_cut;
    when 'audit_log' then
      select count(*) into n from public.audit_log where at < v_cut and at < now() - interval '6 years';
    else
      n := 0;
  end case;
  return n;
end;
$$;

create or replace function private.retention_apply(p_key text, p_months integer)
returns bigint language plpgsql security definer set search_path = ''
as $$
declare v_cut timestamptz := now() - make_interval(months => p_months); n bigint := 0;
begin
  case p_key
    when 'notifications_old' then
      delete from public.notifications where id in (select id from public.notifications where created_at < v_cut order by created_at limit 5000);
    when 'job_event_locations' then
      update public.job_events set lat = null, lng = null
       where id in (select id from public.job_events where at < v_cut and (lat is not null or lng is not null) order by at limit 5000);
    when 'evidence_locations' then
      update public.evidence set lat = null, lng = null
       where id in (select id from public.evidence where taken_at < v_cut and (lat is not null or lng is not null) order by taken_at limit 5000);
    when 'ai_draft_sources' then
      update public.approval_queue set source = '{}'::jsonb
       where id in (select id from public.approval_queue where status <> 'pending' and created_at < v_cut and source <> '{}'::jsonb order by created_at limit 5000);
    when 'dbs_application_forms' then
      update public.dbs_applications set form_data = '{}'::jsonb, admin_notes = null, certificate_reference = null, update_service_id = null
       where id in (select id from public.dbs_applications
                     where status in ('cleared', 'not_cleared', 'withdrawn') and created_at < v_cut
                       and (form_data <> '{}'::jsonb or admin_notes is not null or certificate_reference is not null or update_service_id is not null)
                     order by created_at limit 5000);
    when 'personal_claims' then
      delete from public.verification_claims
       where id in (select id from public.verification_claims
                     where subject_user_id is not null and created_at < v_cut
                       and (status in ('rejected', 'expired') or (valid_until is not null and valid_until < v_cut::date))
                     order by created_at limit 5000);
    when 'stale_invitations' then
      delete from public.org_invites where id in (select id from public.org_invites where created_at < v_cut order by created_at limit 5000);
    when 'audit_log' then
      perform set_config('duly.audit_purge', 'on', true);
      delete from public.audit_log where id in (select id from public.audit_log where at < v_cut and at < now() - interval '6 years' order by at limit 5000);
      perform set_config('duly.audit_purge', 'off', true);
    else
      return 0;   -- report-only rules, and anything unknown, change nothing
  end case;
  get diagnostics n = row_count;
  return n;
end;
$$;
