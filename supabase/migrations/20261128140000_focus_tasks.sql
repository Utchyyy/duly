-- Focus tasks: one-off jobs raised outside a site's routine work schedule ("descale the shower heads", "dust the neon sign before you leave").
-- Raised by the vendor's staff or by the Enterprise (its owner or approvers, or a site manager); done by the vendor's crew with a before and an
-- after photo; kept afterwards as a dated record. They sit between the weekday work schedule and a complaint's rework visit. No pay or price.
--
-- Photos live in the private `focus-evidence` bucket as <task id>/<file>. Reads are limited to the people who can see the task; the crew who
-- clean the site for that vendor, and the vendor's staff, add photos while the task is open.

create table public.focus_tasks (
  id uuid primary key default gen_random_uuid(),
  site_id uuid not null references public.sites(id) on delete cascade,
  vendor_org_id uuid not null references public.organisations(id) on delete cascade,
  area_name text check (area_name is null or length(area_name) between 1 and 100),
  body text not null check (length(body) between 1 and 300),
  urgency text not null default 'normal' check (urgency in ('normal', 'today')),
  due_by timestamptz,
  status text not null default 'open' check (status in ('open', 'done', 'cancelled')),
  raised_by uuid default auth.uid() references auth.users(id) on delete set null,
  raised_by_side text not null check (raised_by_side in ('vendor', 'enterprise', 'duly')),
  created_at timestamptz not null default now(),
  pre_path text check (pre_path is null or (length(pre_path) <= 300 and pre_path like (id::text || '/pre-%'))),
  pre_taken_at timestamptz,
  post_path text check (post_path is null or (length(post_path) <= 300 and post_path like (id::text || '/post-%'))),
  post_taken_at timestamptz,
  job_id uuid references public.jobs(id) on delete set null,
  done_at timestamptz,
  done_by uuid references auth.users(id) on delete set null,
  check (status <> 'done' or (post_path is not null and done_at is not null))
);
create index focus_tasks_site_idx on public.focus_tasks (site_id, status);
create index focus_tasks_vendor_idx on public.focus_tasks (vendor_org_id, status);
create index focus_tasks_raised_by_idx on public.focus_tasks (raised_by);
create index focus_tasks_done_by_idx on public.focus_tasks (done_by);
create index focus_tasks_job_idx on public.focus_tasks (job_id);
alter table public.focus_tasks enable row level security;

-- Someone who cleans this vendor's visits at this site (assigned to a visit that is not cancelled).
create function private.is_site_crew(p_site uuid, p_vendor uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.jobs j join public.job_assignments a on a.job_id = j.id
                  where j.site_id = p_site and j.vendor_org_id = p_vendor and j.status <> 'cancelled' and a.user_id = (select auth.uid()));
$$;

-- The Enterprise's side: its owner or approvers, or a site manager.
create function private.is_site_buyer_manager(p_site uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.sites s where s.id = p_site and private.has_org_role(s.org_id, array['owner', 'approver']::public.member_role[]))
      or private.has_site_access(p_site, array['manager']);
$$;

create function private.can_see_focus(p_task uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select private.is_platform_admin() or exists (
    select 1 from public.focus_tasks t join public.sites s on s.id = t.site_id
     where t.id = p_task
       and (private.is_vendor_staff(t.vendor_org_id) or private.is_site_crew(t.site_id, t.vendor_org_id)
            or private.is_member(s.org_id) or private.has_site_access(t.site_id, array['manager', 'viewer'])));
$$;

-- The vendor's staff and crew for the site may photograph and finish an open task.
create function private.can_work_focus(p_task uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select private.is_platform_admin() or exists (
    select 1 from public.focus_tasks t
     where t.id = p_task and t.status = 'open' and (private.is_vendor_staff(t.vendor_org_id) or private.is_site_crew(t.site_id, t.vendor_org_id)));
$$;

-- The task a file belongs to, read from its path (null rather than an error for a malformed path).
create function private.focus_file_task(p_name text)
returns uuid language plpgsql immutable set search_path = ''
as $$
begin
  return (split_part(p_name, '/', 1))::uuid;
exception when others then
  return null;
end;
$$;

create policy "focus tasks visible" on public.focus_tasks for select to authenticated using (private.can_see_focus(id));
create trigger audit_focus_tasks after insert or update or delete on public.focus_tasks for each row execute function private.audit_row();

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('focus-evidence', 'focus-evidence', false, 10485760, array['image/jpeg', 'image/png', 'image/webp', 'image/heic'])
on conflict (id) do nothing;
create policy "focus photos readable" on storage.objects for select to authenticated
  using (bucket_id = 'focus-evidence' and private.can_see_focus(private.focus_file_task(name)));
create policy "focus photos added by the vendor" on storage.objects for insert to authenticated
  with check (bucket_id = 'focus-evidence' and cardinality(string_to_array(name, '/')) = 2 and private.can_work_focus(private.focus_file_task(name)));

revoke execute on function private.is_site_crew(uuid, uuid), private.is_site_buyer_manager(uuid), private.can_see_focus(uuid), private.can_work_focus(uuid),
  private.focus_file_task(text) from public, anon;
grant execute on function private.is_site_crew(uuid, uuid), private.is_site_buyer_manager(uuid), private.can_see_focus(uuid), private.can_work_focus(uuid),
  private.focus_file_task(text) to authenticated;

-- Raise a task. The vendor must clean this site (a visit that is not cancelled). Vendor staff, the Enterprise side, or Duly.
create function public.raise_focus_task(p_site uuid, p_vendor uuid, p_body text, p_area text default null, p_urgency text default 'normal', p_due timestamptz default null)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare v_side text; v_id uuid;
begin
  if not exists (select 1 from public.sites where id = p_site) then raise exception 'Site not found'; end if;
  if private.is_platform_admin() then v_side := 'duly';
  elsif private.is_vendor_staff(p_vendor) then v_side := 'vendor';
  elsif private.is_site_buyer_manager(p_site) then v_side := 'enterprise';
  else raise exception 'Not allowed to raise a task here'; end if;
  if not exists (select 1 from public.jobs j where j.site_id = p_site and j.vendor_org_id = p_vendor and j.status <> 'cancelled') then
    raise exception 'That vendor does not clean this site';
  end if;
  if p_body is null or length(trim(p_body)) = 0 then raise exception 'Say what needs doing'; end if;
  insert into public.focus_tasks (site_id, vendor_org_id, body, area_name, urgency, due_by, raised_by, raised_by_side)
  values (p_site, p_vendor, trim(p_body), nullif(trim(p_area), ''), p_urgency, p_due, auth.uid(), v_side)
  returning id into v_id;
  return v_id;
end;
$$;

-- Take a task off the list. Whoever raised it, the Enterprise side, or Duly; not a finished one.
create function public.cancel_focus_task(p_task uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare t public.focus_tasks;
begin
  select * into t from public.focus_tasks where id = p_task for update;
  if not found then raise exception 'Task not found'; end if;
  if not (private.is_platform_admin() or private.is_site_buyer_manager(t.site_id) or t.raised_by = auth.uid()) then raise exception 'Not allowed to cancel this task'; end if;
  if t.status <> 'open' then raise exception 'Only an open task can be cancelled'; end if;
  update public.focus_tasks set status = 'cancelled' where id = p_task;
end;
$$;

-- Record the before or after photo (uploaded to focus-evidence first). The vendor's staff or crew for the site.
create function public.set_focus_photo(p_task uuid, p_kind text, p_path text, p_taken_at timestamptz default null)
returns void language plpgsql security definer set search_path = ''
as $$
declare t public.focus_tasks;
begin
  if p_kind not in ('pre', 'post') then raise exception 'The photo is a before (pre) or an after (post)'; end if;
  select * into t from public.focus_tasks where id = p_task for update;
  if not found or not private.can_work_focus(p_task) then raise exception 'Not allowed to add a photo to this task'; end if;
  if p_path is null or p_path not like (p_task::text || '/' || p_kind || '-%') then raise exception 'That file does not belong to this task'; end if;
  if p_kind = 'pre' then update public.focus_tasks set pre_path = p_path, pre_taken_at = coalesce(p_taken_at, now()) where id = p_task;
  else update public.focus_tasks set post_path = p_path, post_taken_at = coalesce(p_taken_at, now()) where id = p_task; end if;
end;
$$;

-- Finish a task. It needs the after photo. p_job optionally names the visit it was done on (the vendor's, at this site).
create function public.complete_focus_task(p_task uuid, p_job uuid default null)
returns void language plpgsql security definer set search_path = ''
as $$
declare t public.focus_tasks;
begin
  select * into t from public.focus_tasks where id = p_task for update;
  if not found or not private.can_work_focus(p_task) then raise exception 'Not allowed to finish this task'; end if;
  if t.post_path is null then raise exception 'Take the after photo first'; end if;
  if p_job is not null and not exists (select 1 from public.jobs j where j.id = p_job and j.site_id = t.site_id and j.vendor_org_id = t.vendor_org_id and j.status <> 'cancelled') then
    raise exception 'That visit is not this vendor''s at this site';
  end if;
  update public.focus_tasks set status = 'done', done_at = now(), done_by = auth.uid(), job_id = p_job where id = p_task;
end;
$$;

revoke all on function public.raise_focus_task(uuid, uuid, text, text, text, timestamptz), public.cancel_focus_task(uuid),
  public.set_focus_photo(uuid, text, text, timestamptz), public.complete_focus_task(uuid, uuid) from public, anon;
grant execute on function public.raise_focus_task(uuid, uuid, text, text, text, timestamptz), public.cancel_focus_task(uuid),
  public.set_focus_photo(uuid, text, text, timestamptz), public.complete_focus_task(uuid, uuid) to authenticated;
