-- A team can be built before anyone has signed in.
--
-- `add_member` used to refuse an email with no account ("No Duly account for ..."). Now, after the same permission checks, it saves a waiting
-- invitation (`org_invites`, which until now only held an Enterprise owner / vendor administrator set up by Duly staff) and the person joins
-- with that role the moment that email first has an account (`private.claim_org_invites`, trigger on `auth.users`). An organisation's own
-- owner / vendor administrator sees and withdraws its waiting invitations (`cancel_org_invite`); Duly staff see all.
alter table public.org_invites drop constraint org_invites_role_check;
alter table public.org_invites add constraint org_invites_role_check check (role <> 'platform_admin');

drop policy "org invites readable by Duly staff" on public.org_invites;
create policy "org invites readable by the organisation's admins and Duly staff" on public.org_invites for select to authenticated
  using ((select private.is_platform_admin())
         or private.has_org_role(org_id, array['owner', 'vendor_admin']::public.member_role[]));

create or replace function public.add_member(p_email text, p_org uuid, p_role public.member_role)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  v_user uuid;
  v_kind public.org_kind;
  v_email text := lower(trim(p_email));
begin
  select kind into v_kind from public.organisations where id = p_org;
  if v_kind is null then raise exception 'Organisation not found'; end if;
  if not private.is_platform_admin() then
    if p_role = 'platform_admin' then raise exception 'Only Duly staff can add Duly staff'; end if;
    if v_kind = 'vendor' and not (private.has_org_role(p_org, array['vendor_admin']::public.member_role[])
                                  and p_role in ('vendor_admin', 'dispatcher', 'operative')) then
      raise exception 'Only your company admin can add vendor staff';
    end if;
    if v_kind = 'buyer' and not (private.has_org_role(p_org, array['owner']::public.member_role[])
                                 and p_role in ('owner', 'approver', 'viewer')) then
      raise exception 'Only the account owner can add people';
    end if;
    if v_kind = 'platform' then raise exception 'Not allowed'; end if;
  end if;
  if p_role = 'platform_admin' then raise exception 'Only Duly staff can add Duly staff'; end if;
  select id into v_user from auth.users where lower(email) = v_email;
  if v_user is null then
    if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Give a valid email address'; end if;
    insert into public.org_invites (org_id, email, role, invited_by) values (p_org, v_email, p_role, (select auth.uid()))
      on conflict (org_id, email, role) do nothing;
    return null;
  end if;
  insert into public.memberships (org_id, user_id, role) values (p_org, v_user, p_role) on conflict do nothing;
  return v_user;
end;
$$;

create function public.cancel_org_invite(p_invite uuid)
returns void language plpgsql security definer set search_path = ''
as $$
declare v_org uuid;
begin
  select org_id into v_org from public.org_invites where id = p_invite;
  if v_org is null then return; end if;
  if not (private.is_platform_admin() or private.has_org_role(v_org, array['owner', 'vendor_admin']::public.member_role[])) then
    raise exception 'Only the organisation''s admin can withdraw an invitation';
  end if;
  delete from public.org_invites where id = p_invite;
end;
$$;
revoke execute on function public.cancel_org_invite(uuid) from public, anon;
grant execute on function public.cancel_org_invite(uuid) to authenticated;
