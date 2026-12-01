-- Duly staff set up an Enterprise or a vendor with its first administrator even when that person has no account yet.
--
-- * `org_invites` holds a waiting invitation (organisation, email, role). Only Duly staff read it; nobody writes it directly.
-- * `admin_create_enterprise` / `admin_create_vendor` now work for any email: with an account the person is made owner / vendor administrator at
--   once; without one the invitation waits and is turned into the membership the moment that email first has an account (`private.claim_org_invites`,
--   run by a trigger on `auth.users`). After that the owner / vendor administrator runs their own team (`add_member`).
-- * `admin_cancel_invite` withdraws a waiting invitation.
create table public.org_invites (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organisations(id) on delete cascade,
  email text not null check (email = lower(email) and length(email) between 3 and 254),
  role public.member_role not null check (role in ('owner', 'vendor_admin')),
  invited_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (org_id, email, role)
);
create index org_invites_email_idx on public.org_invites (email);
create index org_invites_invited_by_idx on public.org_invites (invited_by);
alter table public.org_invites enable row level security;
create policy "org invites readable by Duly staff" on public.org_invites for select to authenticated
  using ((select private.is_platform_admin()));
revoke all on public.org_invites from public, anon, authenticated;
grant select on public.org_invites to authenticated;
create trigger audit_org_invites after insert or delete on public.org_invites for each row execute function private.audit_row('email');

create function private.claim_org_invites(p_user uuid, p_email text)
returns void language plpgsql security definer set search_path = ''
as $$
begin
  insert into public.memberships (org_id, user_id, role)
  select org_id, p_user, role from public.org_invites where email = lower(trim(p_email))
  on conflict do nothing;
  delete from public.org_invites where email = lower(trim(p_email));
end;
$$;
revoke execute on function private.claim_org_invites(uuid, text) from public, anon, authenticated;

create function private.claim_invites_on_signup()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  if new.email is not null then perform private.claim_org_invites(new.id, new.email); end if;
  return new;
end;
$$;
revoke execute on function private.claim_invites_on_signup() from public, anon, authenticated;
create trigger claim_org_invites_on_signup after insert on auth.users for each row execute function private.claim_invites_on_signup();

create or replace function public.admin_create_enterprise(p_name text, p_owner_email text)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare v_org uuid; v_user uuid; v_email text := lower(trim(p_owner_email));
begin
  if not private.is_platform_admin() then raise exception 'Only Duly staff create an Enterprise'; end if;
  if coalesce(length(trim(p_name)), 0) = 0 then raise exception 'Give the Enterprise a name'; end if;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Give a valid email address for the owner'; end if;
  insert into public.organisations (kind, name, segment) values ('buyer', trim(p_name), 'enterprise') returning id into v_org;
  select id into v_user from auth.users where lower(email) = v_email;
  if v_user is null then
    insert into public.org_invites (org_id, email, role, invited_by) values (v_org, v_email, 'owner', (select auth.uid()));
  else
    insert into public.memberships (org_id, user_id, role) values (v_org, v_user, 'owner');
  end if;
  return v_org;
end;
$$;

create or replace function public.admin_create_vendor(p_name text, p_admin_email text)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare v_org uuid; v_user uuid; v_email text := lower(trim(p_admin_email));
begin
  if not private.is_platform_admin() then raise exception 'Only Duly staff create a vendor'; end if;
  if coalesce(length(trim(p_name)), 0) = 0 then raise exception 'Give the vendor a name'; end if;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Give a valid email address for the administrator'; end if;
  insert into public.organisations (kind, name) values ('vendor', trim(p_name)) returning id into v_org;
  select id into v_user from auth.users where lower(email) = v_email;
  if v_user is null then
    insert into public.org_invites (org_id, email, role, invited_by) values (v_org, v_email, 'vendor_admin', (select auth.uid()));
  else
    insert into public.memberships (org_id, user_id, role) values (v_org, v_user, 'vendor_admin');
  end if;
  return v_org;
end;
$$;

create function public.admin_cancel_invite(p_invite uuid)
returns void language plpgsql security definer set search_path = ''
as $$
begin
  if not private.is_platform_admin() then raise exception 'Only Duly staff withdraw an invitation'; end if;
  delete from public.org_invites where id = p_invite;
end;
$$;
revoke execute on function public.admin_cancel_invite(uuid) from public, anon;
grant execute on function public.admin_cancel_invite(uuid) to authenticated;
