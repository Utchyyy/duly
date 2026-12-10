-- Every time an Enterprise's member opens a vendor's company document, the database records it.
-- * `open_claim_document(path)` is the only way in: it checks the same access as before, writes a row, and only then can storage hand out the file
--   (the Enterprise's storage read policy needs a row from the last two minutes for that person and file, so the log cannot be skipped).
-- * Duly staff and the vendor's own staff open files without a row: it is the vendor's own document, or Duly's support work.
-- * Duly staff read the log (and it goes to the audit trail); the vendor's admin and dispatcher staff see which Enterprise opened a claim's
--   document and when (`claim_document_opens_for`), never the person.
create table public.claim_document_opens (
  id uuid primary key default gen_random_uuid(),
  claim_id uuid not null references public.verification_claims(id) on delete cascade,
  vendor_org_id uuid not null references public.organisations(id) on delete cascade,
  enterprise_org_id uuid references public.organisations(id) on delete set null,
  user_id uuid references auth.users(id) on delete set null,
  path text not null,
  opened_at timestamptz not null default now()
);
create index claim_document_opens_claim_idx on public.claim_document_opens (claim_id, opened_at desc);
create index claim_document_opens_vendor_idx on public.claim_document_opens (vendor_org_id);
create index claim_document_opens_enterprise_idx on public.claim_document_opens (enterprise_org_id);
create index claim_document_opens_user_idx on public.claim_document_opens (user_id, path, opened_at desc);
alter table public.claim_document_opens enable row level security;
create policy "document opens readable by Duly staff" on public.claim_document_opens for select to authenticated
  using ((select private.is_platform_admin()));
create trigger audit_claim_document_opens after insert on public.claim_document_opens for each row execute function private.audit_row();

-- May this person's storage read go through? Vendor staff and Duly as before; an Enterprise member only just after logging the opening.
create function private.may_read_claim_file(p_name text)
returns boolean language sql stable security definer set search_path = ''
as $$
  select private.is_platform_admin() or private.is_vendor_staff(private.claim_file_org(p_name))
      or (private.enterprise_can_read_claim_file(p_name)
          and exists (select 1 from public.claim_document_opens o
                       where o.user_id = (select auth.uid()) and o.path = p_name and o.opened_at > now() - interval '2 minutes'));
$$;
revoke execute on function private.may_read_claim_file(text) from public, anon;
grant execute on function private.may_read_claim_file(text) to authenticated;

drop policy "claim files readable" on storage.objects;
create policy "claim files readable" on storage.objects for select to authenticated
  using (bucket_id = 'claim-evidence' and private.may_read_claim_file(name));

create function public.open_claim_document(p_path text)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare
  v_claim uuid := private.claim_file_claim(p_path); v_vendor uuid := private.claim_file_org(p_path); v_ent uuid;
begin
  if (select auth.uid()) is null then raise exception 'Sign in first' using errcode = '28000'; end if;
  if private.is_platform_admin() or private.is_vendor_staff(v_vendor) then return true; end if;
  if not private.enterprise_can_read_claim_file(p_path) then raise exception 'Not found, or you do not have access' using errcode = '42501'; end if;
  -- the Enterprise it was opened for: one the person belongs to that has the vendor on its roster, else any Enterprise of theirs
  select o.id into v_ent from public.memberships m join public.organisations o on o.id = m.org_id
   where m.user_id = (select auth.uid()) and o.kind = 'buyer' and o.segment = 'enterprise'
   order by exists (select 1 from public.enterprise_vendors ev where ev.enterprise_org_id = o.id and ev.vendor_org_id = v_vendor) desc, o.id limit 1;
  insert into public.claim_document_opens (claim_id, vendor_org_id, enterprise_org_id, user_id, path)
    values (v_claim, v_vendor, v_ent, (select auth.uid()), p_path);
  return true;
end;
$$;
revoke execute on function public.open_claim_document(text) from public, anon;
grant execute on function public.open_claim_document(text) to authenticated;

create function public.claim_document_opens_for(p_claim uuid)
returns table (enterprise_name text, opened_at timestamptz)
language plpgsql stable security definer set search_path = ''
as $$
declare v_vendor uuid;
begin
  select c.org_id into v_vendor from public.verification_claims c where c.id = p_claim;
  if v_vendor is null or not (private.is_platform_admin() or private.is_vendor_staff(v_vendor)) then
    raise exception 'Not found, or you do not have access' using errcode = '42501';
  end if;
  return query select coalesce(e.name, 'An Enterprise'), o.opened_at
    from public.claim_document_opens o left join public.organisations e on e.id = o.enterprise_org_id
   where o.claim_id = p_claim order by o.opened_at desc limit 50;
end;
$$;
revoke execute on function public.claim_document_opens_for(uuid) from public, anon;
grant execute on function public.claim_document_opens_for(uuid) to authenticated;
