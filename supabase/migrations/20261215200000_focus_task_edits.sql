-- Crew on site have discretion over the vendor's own one-off tasks: while checked in to a visit at the site they can reword, move or remove a task
-- the vendor side raised (their own or a colleague's), as well as add one (raise_focus_task). A task the Enterprise raised stays the Enterprise's:
-- the crew can do it or photograph it but not reword or remove it. Vendor staff and Duly can do the same from Pro and Admin.
create function private.can_change_focus(p_task uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.focus_tasks t
     where t.id = p_task and t.status = 'open'
       and (private.is_platform_admin()
            or t.raised_by is not distinct from (select auth.uid())
            or (t.raised_by_side = 'enterprise' and private.is_site_buyer_manager(t.site_id))
            or (t.raised_by_side <> 'enterprise' and (private.is_vendor_staff(t.vendor_org_id) or private.crew_on_site(t.site_id, t.vendor_org_id)))));
$$;
revoke execute on function private.can_change_focus(uuid) from public, anon;
grant execute on function private.can_change_focus(uuid) to authenticated;

-- Remove an open task: who may change it (above), or the Enterprise side for any task at its site.
create or replace function public.cancel_focus_task(p_task uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare t public.focus_tasks;
begin
  select * into t from public.focus_tasks where id = p_task for update;
  if not found then raise exception 'Task not found'; end if;
  if not (private.can_change_focus(p_task) or private.is_site_buyer_manager(t.site_id) or private.is_platform_admin()) then
    if t.status <> 'open' then raise exception 'Only an open task can be cancelled'; end if;
    raise exception 'Not allowed to cancel this task';
  end if;
  if t.status <> 'open' then raise exception 'Only an open task can be cancelled'; end if;
  update public.focus_tasks set status = 'cancelled' where id = p_task;
end;
$$;

-- Reword an open task or change where it is. A new wording clears nothing else (photos stay).
create function public.update_focus_task(p_task uuid, p_body text, p_area text default null)
returns void language plpgsql security definer set search_path = ''
as $$
declare t public.focus_tasks;
begin
  select * into t from public.focus_tasks where id = p_task for update;
  if not found then raise exception 'Task not found'; end if;
  if t.status <> 'open' then raise exception 'Only an open task can be changed'; end if;
  if not private.can_change_focus(p_task) then raise exception 'Not allowed to change this task'; end if;
  if p_body is null or length(trim(p_body)) = 0 then raise exception 'Say what needs doing'; end if;
  update public.focus_tasks set body = trim(p_body), area_name = nullif(trim(coalesce(p_area, '')), '') where id = p_task;
end;
$$;
revoke all on function public.update_focus_task(uuid, text, text) from public, anon;
grant execute on function public.update_focus_task(uuid, text, text) to authenticated;
