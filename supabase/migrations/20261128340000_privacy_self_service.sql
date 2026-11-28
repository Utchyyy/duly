-- Privacy self-service: download your data, and ask for your account and data to be erased.
--
-- * `my_data_export()` returns, as one JSON document, the data Duly holds about the signed-in person that is theirs to have: account, profile, the
--   organisations and roles they hold, notifications and settings, visits they were assigned to, photos they took (with the time and place), ticks and
--   verdicts they made, problems they reported, rota, leave and availability, site access, focus tasks they raised or finished, any labour-exchange
--   profile, DBS applications and personal checks, and their erasure requests. Only their own rows: nothing about anyone else.
-- * Erasure is a request that Duly staff carry out (`request_erasure`, then `admin_complete_erasure` or `admin_decline_erasure` with a reason), not
--   something that happens on a click, because some records have to stay (payments, the audit trail, a vendor's history of a clean) and a person who is
--   the only administrator of an organisation with work in progress cannot simply vanish. Completing it deletes the person's account and everything that
--   hangs off it (profile, memberships, notifications, rota, assignments, personal checks, labour-exchange profile and DBS applications); records the
--   business keeps (a photo, a complaint, a tick) stay but no longer name them. The request itself keeps no email address once it is decided.
-- * `issues.raised_by` was `not null` yet `on delete set null`, which would have made deleting anyone who ever reported a problem fail; it may now be empty.

alter table public.issues alter column raised_by drop not null;

create table public.erasure_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users(id) on delete set null,
  email text,
  status text not null default 'requested' check (status in ('requested', 'done', 'declined', 'withdrawn')),
  requested_at timestamptz not null default now(),
  decided_at timestamptz,
  decided_by uuid references auth.users(id) on delete set null,
  decision_note text check (decision_note is null or length(decision_note) <= 300)
);
create index erasure_requests_user_idx on public.erasure_requests (user_id);
create index erasure_requests_decided_by_idx on public.erasure_requests (decided_by);
create unique index erasure_requests_one_open on public.erasure_requests (user_id) where status = 'requested';
alter table public.erasure_requests enable row level security;
create policy "erasure requests readable" on public.erasure_requests for select to authenticated
  using (user_id = (select auth.uid()) or private.is_platform_admin());
-- The audit trail records that a request was made and decided, but never copies the email address.
create trigger audit_erasure_requests after insert or update on public.erasure_requests for each row execute function private.audit_row('email');

create function public.my_data_export()
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare me uuid := (select auth.uid());
begin
  if me is null then raise exception 'Sign in to download your data'; end if;
  return jsonb_build_object(
    'about_this_file', 'The data Duly holds about you that is yours to download, taken at the time shown. Photo files themselves are not in it, only where they are kept.',
    'generated_at', now(),
    'account', (select jsonb_build_object('id', u.id, 'email', u.email, 'created_at', u.created_at) from auth.users u where u.id = me),
    'profile', (select to_jsonb(p) - 'id' from public.profiles p where p.id = me),
    'organisations_and_roles', coalesce((select jsonb_agg(jsonb_build_object('organisation', o.name, 'kind', o.kind, 'role', m.role) order by o.name)
                                           from public.memberships m join public.organisations o on o.id = m.org_id where m.user_id = me), '[]'),
    'notification_settings', (select to_jsonb(s) - 'user_id' from public.notification_settings s where s.user_id = me),
    'notifications', coalesce((select jsonb_agg(jsonb_build_object('title', n.title, 'body', n.body, 'category', n.category, 'created_at', n.created_at, 'read_at', n.read_at) order by n.created_at desc)
                                 from (select * from public.notifications where user_id = me order by created_at desc limit 500) n), '[]'),
    'visits_you_were_assigned', coalesce((select jsonb_agg(jsonb_build_object('visit', j.id, 'scheduled_start', j.scheduled_start, 'site', s.name, 'role', a.role, 'status', j.status) order by j.scheduled_start desc)
                                            from public.job_assignments a join public.jobs j on j.id = a.job_id join public.sites s on s.id = j.site_id where a.user_id = me), '[]'),
    'photos_you_took', coalesce((select jsonb_agg(jsonb_build_object('visit', e.job_id, 'area', e.area_id, 'kind', e.kind, 'file', e.storage_path, 'taken_at', e.taken_at, 'lat', e.lat, 'lng', e.lng, 'on_site', e.within_geofence) order by e.created_at desc)
                                   from public.evidence e where e.uploaded_by = me), '[]'),
    'areas_you_ticked', coalesce((select jsonb_agg(jsonb_build_object('visit', r.job_id, 'area', r.plan_item_id, 'done_at', r.done_at) order by r.done_at desc) from public.plan_results r where r.done_by = me), '[]'),
    'verdicts_you_gave', coalesce((select jsonb_agg(jsonb_build_object('visit', r.job_id, 'area', r.plan_item_id, 'verdict', r.verdict, 'at', r.verdict_at) order by r.verdict_at desc) from public.plan_results r where r.verdict_by = me), '[]'),
    'problems_you_reported', coalesce((select jsonb_agg(jsonb_build_object('visit', i.job_id, 'kind', i.kind, 'description', i.description, 'status', i.status, 'resolution', i.resolution, 'created_at', i.created_at) order by i.created_at desc)
                                         from public.issues i where i.raised_by = me), '[]'),
    'rota', coalesce((select jsonb_agg(jsonb_build_object('weekday', s.weekday, 'role', s.role) order by s.weekday) from public.rota_slots s where s.user_id = me), '[]'),
    'leave', coalesce((select jsonb_agg(jsonb_build_object('from', l.starts_on, 'to', l.ends_on, 'note', l.note) order by l.starts_on) from public.crew_leave l where l.user_id = me), '[]'),
    'days_you_cannot_work', coalesce((select jsonb_agg(d.weekday order by d.weekday) from public.crew_unavailable_days d where d.user_id = me), '[]'),
    'site_access', coalesce((select jsonb_agg(jsonb_build_object('site', s.name, 'role', a.role, 'granted_at', a.created_at)) from public.site_access a join public.sites s on s.id = a.site_id where a.user_id = me), '[]'),
    'focus_tasks_you_raised_or_finished', coalesce((select jsonb_agg(jsonb_build_object('task', f.body, 'status', f.status, 'created_at', f.created_at, 'done_at', f.done_at, 'raised_by_you', f.raised_by = me, 'finished_by_you', f.done_by = me))
                                                      from public.focus_tasks f where f.raised_by = me or f.done_by = me), '[]'),
    'personal_checks', coalesce((select jsonb_agg(jsonb_build_object('kind', c.kind, 'status', c.status, 'reference', c.reference, 'valid_until', c.valid_until, 'notes', c.notes, 'created_at', c.created_at))
                                   from public.verification_claims c where c.subject_user_id = me), '[]'),
    'labour_exchange_profile', (select to_jsonb(w) - 'id' - 'user_id' - 'vendor_org_id' from public.workers w where w.user_id = me),
    'dbs_applications', coalesce((select jsonb_agg(to_jsonb(d) - 'id' - 'worker_id') from public.dbs_applications d join public.workers w on w.id = d.worker_id where w.user_id = me), '[]'),
    'erasure_requests', coalesce((select jsonb_agg(jsonb_build_object('requested_at', q.requested_at, 'status', q.status, 'decided_at', q.decided_at, 'note', q.decision_note) order by q.requested_at) from public.erasure_requests q where q.user_id = me), '[]')
  );
end;
$$;

-- Ask for the account and data to be erased. One open request at a time; asking again returns the one already open. Duly staff are told.
create function public.request_erasure()
returns uuid language plpgsql security definer set search_path = ''
as $$
declare me uuid := (select auth.uid()); v_id uuid; v_duly uuid;
begin
  if me is null then raise exception 'Sign in to ask for your data to be erased'; end if;
  select id into v_id from public.erasure_requests where user_id = me and status = 'requested';
  if v_id is not null then return v_id; end if;
  insert into public.erasure_requests (user_id, email) values (me, (select u.email from auth.users u where u.id = me)) returning id into v_id;
  begin
    select id into v_duly from public.organisations where kind = 'platform';
    perform private.notify_org(v_duly, array['platform_admin']::public.member_role[], 'issues', 'erasure_requested', 'An erasure request is waiting',
      'Someone has asked for their account and data to be erased. Open Erasure requests to carry it out or say why not.', '/admin/erasure', 'erasure-req:' || v_id);
  exception when others then
    raise warning 'notification (erasure request) failed: %', sqlerrm;
  end;
  return v_id;
end;
$$;

create function public.withdraw_erasure_request()
returns void language plpgsql security definer set search_path = ''
as $$
declare me uuid := (select auth.uid());
begin
  if me is null then raise exception 'Sign in first'; end if;
  update public.erasure_requests set status = 'withdrawn', decided_at = now(), email = null where user_id = me and status = 'requested';
end;
$$;

-- Why a person cannot be erased yet: the only owner or vendor administrator of an organisation that still has work. Null if nothing stops it.
create function private.erasure_blocker(p_user uuid)
returns text language plpgsql stable security definer set search_path = ''
as $$
declare r record;
begin
  for r in select m.org_id, m.role, o.name from public.memberships m join public.organisations o on o.id = m.org_id
            where m.user_id = p_user and m.role in ('owner', 'vendor_admin') order by o.name loop
    if not exists (select 1 from public.memberships x where x.org_id = r.org_id and x.role = r.role and x.user_id <> p_user)
       and (exists (select 1 from public.contracts c where (c.buyer_org_id = r.org_id or c.vendor_org_id = r.org_id) and c.status in ('active', 'paused'))
            or exists (select 1 from public.jobs j where (j.buyer_org_id = r.org_id or j.vendor_org_id = r.org_id) and j.status in ('requested', 'matched', 'en_route', 'on_site', 'in_progress', 'completed', 'disputed'))) then
      return format('%s: this person is its only %s and it still has work in progress. Add another %s first.', r.name, replace(r.role::text, '_', ' '), replace(r.role::text, '_', ' '));
    end if;
  end loop;
  return null;
end;
$$;

create function public.admin_erasure_requests()
returns table (id uuid, email text, status text, requested_at timestamptz, decided_at timestamptz, decision_note text, has_account boolean, blocker text)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not private.is_platform_admin() then raise exception 'Only Duly staff can see erasure requests'; end if;
  return query
  select q.id, q.email, q.status, q.requested_at, q.decided_at, q.decision_note, q.user_id is not null, case when q.status = 'requested' and q.user_id is not null then private.erasure_blocker(q.user_id) end
    from public.erasure_requests q
   order by (q.status = 'requested') desc, q.requested_at desc, q.id;
end;
$$;

-- Carry out an erasure: delete the account and what hangs off it. Refused for Duly staff and while the blocker above stands.
create function public.admin_complete_erasure(p_request uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare r public.erasure_requests; v_blocker text;
begin
  if not private.is_platform_admin() then raise exception 'Only Duly staff can carry out an erasure'; end if;
  select * into r from public.erasure_requests where id = p_request for update;
  if not found or r.status <> 'requested' then raise exception 'That request is not waiting'; end if;
  if r.user_id is null then raise exception 'That person no longer has an account'; end if;
  if exists (select 1 from public.memberships where user_id = r.user_id and role = 'platform_admin') then raise exception 'A Duly staff account cannot be erased this way'; end if;
  v_blocker := private.erasure_blocker(r.user_id);
  if v_blocker is not null then raise exception '%', v_blocker; end if;
  delete from public.workers where user_id = r.user_id;          -- their labour-exchange profile, screening and DBS applications go with it
  delete from auth.users where id = r.user_id;                   -- the account, and everything that cascades from it
  update public.erasure_requests set status = 'done', decided_at = now(), decided_by = (select auth.uid()), email = null where id = p_request;
end;
$$;

create function public.admin_decline_erasure(p_request uuid, p_reason text)
returns void language plpgsql security definer set search_path = ''
as $$
declare r public.erasure_requests;
begin
  if not private.is_platform_admin() then raise exception 'Only Duly staff can decide an erasure request'; end if;
  if p_reason is null or length(trim(p_reason)) < 5 then raise exception 'Say why, so the person can be told'; end if;
  select * into r from public.erasure_requests where id = p_request for update;
  if not found or r.status <> 'requested' then raise exception 'That request is not waiting'; end if;
  update public.erasure_requests set status = 'declined', decided_at = now(), decided_by = (select auth.uid()), decision_note = left(trim(p_reason), 300), email = null where id = p_request;
end;
$$;

revoke execute on function private.erasure_blocker(uuid) from public, anon, authenticated;
revoke all on function public.my_data_export(), public.request_erasure(), public.withdraw_erasure_request(), public.admin_erasure_requests(),
  public.admin_complete_erasure(uuid), public.admin_decline_erasure(uuid, text) from public, anon;
grant execute on function public.my_data_export(), public.request_erasure(), public.withdraw_erasure_request(), public.admin_erasure_requests(),
  public.admin_complete_erasure(uuid), public.admin_decline_erasure(uuid, text) to authenticated;
