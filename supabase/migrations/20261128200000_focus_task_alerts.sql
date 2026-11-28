-- Focus task alerts: tell people when one is raised, done or overdue, and list the overdue ones for the dispatch board and Delivery view.
--
-- * A task marked "today" now gets a time: the end of that day in the site's market timezone (a task can also be given a time directly).
-- * Raised by the Enterprise or Duly: the vendor's admin and dispatcher staff are told. Done, when the Enterprise raised it: the Enterprise's
--   owner and approvers are told. Overdue (past its time, up to a day): both sides, once for each task. Notes name the organisation and the site
--   but never repeat the task's text (free text, and email goes through a third party), and never carry pay, price, address or crew names.
-- * A problem sending a note is only a warning and never stops the task being raised or finished.
-- * `overdue_focus_tasks` works out what is overdue in SQL for the Pro dispatch board (a vendor) and the Enterprise Delivery view.

create or replace function public.raise_focus_task(p_site uuid, p_vendor uuid, p_body text, p_area text default null, p_urgency text default 'normal', p_due timestamptz default null)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare v_side text; v_id uuid; v_tz text; v_due timestamptz;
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
  v_due := p_due;
  if v_due is null and p_urgency = 'today' then
    select coalesce(m.timezone, 'UTC') into v_tz from public.sites s join public.organisations o on o.id = s.org_id left join public.markets m on m.code = o.market where s.id = p_site;
    v_tz := coalesce(v_tz, 'UTC');
    v_due := (date_trunc('day', now() at time zone v_tz) + interval '1 day') at time zone v_tz;
  end if;
  insert into public.focus_tasks (site_id, vendor_org_id, body, area_name, urgency, due_by, raised_by, raised_by_side)
  values (p_site, p_vendor, trim(p_body), nullif(trim(p_area), ''), p_urgency, v_due, auth.uid(), v_side)
  returning id into v_id;
  return v_id;
end;
$$;

create function private.notify_focus_task()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare v_site_org uuid; v_site text;
begin
  begin
    select s.org_id, s.name into v_site_org, v_site from public.sites s where s.id = new.site_id;
    if tg_op = 'INSERT' and new.raised_by_side in ('enterprise', 'duly') then
      perform private.notify_org(new.vendor_org_id, array['vendor_admin', 'dispatcher']::public.member_role[], 'jobs', 'focus_task_raised',
        'A focus task was raised',
        format('%s asked for a one-off job at %s.%s', case when new.raised_by_side = 'duly' then 'Duly' else private.org_name(v_site_org) end, v_site,
               case when new.urgency = 'today' then ' It needs doing today.' else '' end),
        '/pro/focus', 'focus-raised:' || new.id);
    elsif tg_op = 'UPDATE' and new.status = 'done' and old.status <> 'done' and new.raised_by_side = 'enterprise' then
      perform private.notify_org(v_site_org, array['owner', 'approver']::public.member_role[], 'jobs', 'focus_task_done',
        'A focus task is done',
        format('%s finished a one-off job at %s. The before and after photos are on Focus tasks.', private.org_name(new.vendor_org_id), v_site),
        '/enterprise/focus', 'focus-done:' || new.id);
    end if;
  exception when others then
    raise warning 'notification (focus task) failed: %', sqlerrm;
  end;
  return null;
end;
$$;
create trigger focus_tasks_notify after insert or update on public.focus_tasks for each row execute function private.notify_focus_task();

-- Tell both sides, once, that an open task is past its time. Tasks more than a day overdue are not announced (old history).
create function private.notify_overdue_focus()
returns void language plpgsql security definer set search_path = ''
as $$
declare t record;
begin
  for t in select f.id, f.vendor_org_id, s.org_id as site_org, s.name as site
             from public.focus_tasks f join public.sites s on s.id = f.site_id
            where f.status = 'open' and f.due_by is not null and f.due_by < now() and f.due_by > now() - interval '1 day' loop
    begin
      perform private.notify_org(t.vendor_org_id, array['vendor_admin', 'dispatcher']::public.member_role[], 'jobs', 'focus_task_overdue',
        'A focus task is overdue', format('A one-off job at %s is past its time.', t.site), '/pro/focus', 'focus-overdue-v:' || t.id);
      perform private.notify_org(t.site_org, array['owner', 'approver']::public.member_role[], 'jobs', 'focus_task_overdue',
        'A focus task is overdue', format('%s has not finished a one-off job at %s.', private.org_name(t.vendor_org_id), t.site), '/enterprise/focus', 'focus-overdue-e:' || t.id);
    exception when others then
      raise warning 'notification (focus overdue) failed: %', sqlerrm;
    end;
  end loop;
end;
$$;

-- Open tasks past their time, longest overdue first. Give a vendor (its staff or Duly) or an Enterprise (its members or Duly), not both.
create function public.overdue_focus_tasks(p_vendor uuid default null, p_enterprise uuid default null)
returns table (task_id uuid, site_name text, vendor_name text, area_name text, body text, urgency text, due_by timestamptz, hours_overdue integer, raised_by_side text)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if (p_vendor is null) = (p_enterprise is null) then raise exception 'Ask for one vendor or one Enterprise'; end if;
  if p_vendor is not null and not (private.is_platform_admin() or private.is_vendor_staff(p_vendor)) then raise exception 'Not allowed to see these tasks'; end if;
  if p_enterprise is not null then
    if not (private.is_platform_admin() or private.is_member(p_enterprise)) then raise exception 'Not allowed to see these tasks'; end if;
    if not private.is_enterprise(p_enterprise) then raise exception 'That is not an Enterprise'; end if;
  end if;
  return query
  select f.id, s.name, vo.name, f.area_name, f.body, f.urgency, f.due_by, floor(extract(epoch from (now() - f.due_by)) / 3600)::integer, f.raised_by_side
    from public.focus_tasks f
    join public.sites s on s.id = f.site_id
    join public.organisations vo on vo.id = f.vendor_org_id
   where f.status = 'open' and f.due_by is not null and f.due_by < now()
     and (f.vendor_org_id = p_vendor or s.org_id = p_enterprise)
   order by f.due_by, f.id;
end;
$$;

revoke execute on function private.notify_focus_task(), private.notify_overdue_focus() from public, anon, authenticated;
revoke all on function public.overdue_focus_tasks(uuid, uuid) from public, anon;
grant execute on function public.overdue_focus_tasks(uuid, uuid) to authenticated;

-- Scan for overdue tasks every five minutes where pg_cron is available; elsewhere (the test database) it is called directly.
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron;
    if exists (select 1 from cron.job where jobname = 'duly-notify-focus-overdue') then
      perform cron.unschedule('duly-notify-focus-overdue');
    end if;
    perform cron.schedule('duly-notify-focus-overdue', '*/5 * * * *', 'select private.notify_overdue_focus()');
  end if;
end $$;
