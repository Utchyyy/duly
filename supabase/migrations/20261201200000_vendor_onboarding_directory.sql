-- Duly onboards vendors; Enterprises see them and do a second layer of checks.
--
-- * `vendor_onboarding`: a vendor Duly staff have marked onboarded (`admin_set_vendor_onboarded`, reversible). Every Enterprise's members, the vendor's own
--   staff and Duly can see which vendors are onboarded; nobody writes the table directly.
-- * `enterprise_vendor_directory`: the onboarded vendors with their Duly check state and whether this Enterprise has them on its roster.
-- * `enterprise_join_vendor`: an Enterprise's owner or approvers put an onboarded vendor on their own roster (active), without Duly.
-- * An Enterprise can review the company claims of, and open the documents behind, any onboarded vendor (not only roster vendors): never DBS or right to work.
-- * Vendors already on a roster are treated as onboarded (Duly appointed them).
create table public.vendor_onboarding (
  vendor_org_id uuid primary key references public.organisations(id) on delete cascade,
  onboarded_by uuid default auth.uid() references auth.users(id) on delete set null,
  onboarded_at timestamptz not null default now(),
  note text check (length(note) <= 500)
);
create index vendor_onboarding_by_idx on public.vendor_onboarding (onboarded_by);
alter table public.vendor_onboarding enable row level security;

create function private.vendor_onboarded(p_vendor uuid)
returns boolean language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.vendor_onboarding where vendor_org_id = p_vendor); $$;
revoke execute on function private.vendor_onboarded(uuid) from public, anon;
grant execute on function private.vendor_onboarded(uuid) to authenticated, service_role;

create function private.is_enterprise_member()
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.memberships m join public.organisations o on o.id = m.org_id
                  where m.user_id = (select auth.uid()) and o.kind = 'buyer' and o.segment = 'enterprise');
$$;
revoke execute on function private.is_enterprise_member() from public, anon;
grant execute on function private.is_enterprise_member() to authenticated, service_role;

create policy "onboarding visible" on public.vendor_onboarding for select to authenticated
  using (private.is_platform_admin() or private.is_vendor_staff(vendor_org_id) or private.is_enterprise_member());
create trigger audit_vendor_onboarding after insert or update or delete on public.vendor_onboarding for each row execute function private.audit_row();

insert into public.vendor_onboarding (vendor_org_id, onboarded_by)
  select distinct vendor_org_id, null::uuid from public.enterprise_vendors on conflict do nothing;

create function public.admin_set_vendor_onboarded(p_vendor uuid, p_onboarded boolean, p_note text default null)
returns void language plpgsql security definer set search_path = ''
as $$
begin
  if not private.is_platform_admin() then raise exception 'Only Duly staff onboard a vendor'; end if;
  if not exists (select 1 from public.organisations o where o.id = p_vendor and o.kind = 'vendor') then raise exception 'That is not a vendor'; end if;
  if p_onboarded then
    insert into public.vendor_onboarding (vendor_org_id, onboarded_by, note) values (p_vendor, (select auth.uid()), nullif(trim(coalesce(p_note, '')), ''))
      on conflict (vendor_org_id) do update set note = excluded.note;
  else
    delete from public.vendor_onboarding where vendor_org_id = p_vendor;
  end if;
end;
$$;
revoke execute on function public.admin_set_vendor_onboarded(uuid, boolean, text) from public, anon;
grant execute on function public.admin_set_vendor_onboarded(uuid, boolean, text) to authenticated;

create function public.enterprise_vendor_directory(p_enterprise uuid)
returns table (vendor_org_id uuid, vendor_name text, verification_tier smallint, onboarded_at timestamptz, roster_status text,
               company_claims int, duly_verified_claims int)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not (private.is_member(p_enterprise) or private.is_platform_admin()) then raise exception 'Not allowed to see this Enterprise''s vendors'; end if;
  return query
  select o.id, o.name, o.verification_tier, vo.onboarded_at, ev.status,
         (select count(*)::int from public.verification_claims c where c.org_id = o.id and c.subject_user_id is null),
         (select count(*)::int from public.verification_claims c where c.org_id = o.id and c.subject_user_id is null and c.status = 'verified')
    from public.vendor_onboarding vo
    join public.organisations o on o.id = vo.vendor_org_id
    left join public.enterprise_vendors ev on ev.vendor_org_id = o.id and ev.enterprise_org_id = p_enterprise
   order by o.name;
end;
$$;
revoke execute on function public.enterprise_vendor_directory(uuid) from public, anon;
grant execute on function public.enterprise_vendor_directory(uuid) to authenticated;

create function public.enterprise_join_vendor(p_enterprise uuid, p_vendor uuid)
returns void language plpgsql security definer set search_path = ''
as $$
begin
  if not (private.has_org_role(p_enterprise, array['owner', 'approver']::public.member_role[]) or private.is_platform_admin()) then
    raise exception 'Only the Enterprise''s owner or approvers can add a vendor to its roster';
  end if;
  if not private.is_enterprise(p_enterprise) then raise exception 'That is not an Enterprise'; end if;
  if not private.vendor_onboarded(p_vendor) then raise exception 'That vendor has not been onboarded by Duly'; end if;
  insert into public.enterprise_vendors (enterprise_org_id, vendor_org_id, status, status_changed_by, status_changed_at)
    values (p_enterprise, p_vendor, 'active', (select auth.uid()), now())
    on conflict (enterprise_org_id, vendor_org_id) do update
      set status = 'active', status_changed_by = excluded.status_changed_by, status_changed_at = excluded.status_changed_at
      where public.enterprise_vendors.status = 'invited';
end;
$$;
revoke execute on function public.enterprise_join_vendor(uuid, uuid) from public, anon;
grant execute on function public.enterprise_join_vendor(uuid, uuid) to authenticated;

-- Review any onboarded vendor's company claim (roster vendors as before).
create or replace function public.enterprise_review_claim(p_enterprise uuid, p_claim uuid, p_decision text, p_note text default null)
returns void language plpgsql security definer set search_path = ''
as $$
declare c public.verification_claims;
begin
  if not (private.has_org_role(p_enterprise, array['owner', 'approver']::public.member_role[]) or private.is_platform_admin()) then
    raise exception 'Only the Enterprise''s owner or approvers can review a claim';
  end if;
  if p_decision not in ('accepted', 'rejected') then raise exception 'A claim is accepted or rejected'; end if;
  if p_decision = 'rejected' and nullif(trim(coalesce(p_note, '')), '') is null then raise exception 'Say why the claim is rejected so the vendor can put it right'; end if;
  select * into c from public.verification_claims where id = p_claim;
  if not found or c.subject_user_id is not null then raise exception 'That is not a company claim'; end if;
  if not (private.vendor_onboarded(c.org_id)
          or exists (select 1 from public.enterprise_vendors ev where ev.enterprise_org_id = p_enterprise and ev.vendor_org_id = c.org_id)) then
    raise exception 'That vendor is not on this Enterprise''s roster and has not been onboarded by Duly';
  end if;
  insert into public.enterprise_claim_reviews (enterprise_org_id, claim_id, decision, note, reviewed_by, reviewed_at)
    values (p_enterprise, p_claim, p_decision, nullif(trim(coalesce(p_note, '')), ''), (select auth.uid()), now())
    on conflict (enterprise_org_id, claim_id) do update
      set decision = excluded.decision, note = excluded.note, reviewed_by = excluded.reviewed_by, reviewed_at = excluded.reviewed_at;
end;
$$;

-- Compliance covers every onboarded vendor and every roster vendor; roster_status is empty for one not on the roster.
create or replace function public.enterprise_vendor_compliance(p_enterprise uuid)
returns table (vendor_org_id uuid, vendor_name text, roster_status text, kind public.claim_kind, state text,
               claim_id uuid, reference text, valid_until date, duly_status text, reviewed_at timestamptz, note text, evidence_path text)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not (private.is_member(p_enterprise) or private.is_platform_admin()) then raise exception 'Not allowed to see this Enterprise''s vendors'; end if;
  return query
  select o.id, o.name, ev.status, rq.kind,
         case
           when cl.id is null then 'not_sent'
           when cl.valid_until is not null and cl.valid_until < current_date then 'expired'
           when rv.decision = 'rejected' then 'rejected'
           when rv.decision = 'accepted' then 'accepted'
           else 'awaiting'
         end,
         cl.id, cl.reference, cl.valid_until, cl.status::text, rv.reviewed_at, rv.note, cl.evidence_path
    from public.organisations o
    left join public.enterprise_vendors ev on ev.vendor_org_id = o.id and ev.enterprise_org_id = p_enterprise
    join public.enterprise_requirements rq on rq.enterprise_org_id = p_enterprise
    left join lateral (
      select c.* from public.verification_claims c
       where c.org_id = o.id and c.subject_user_id is null and c.kind = rq.kind
       order by c.created_at desc, c.id limit 1) cl on true
    left join public.enterprise_claim_reviews rv on rv.claim_id = cl.id and rv.enterprise_org_id = p_enterprise
   where o.kind = 'vendor' and (ev.vendor_org_id is not null or private.vendor_onboarded(o.id))
   order by o.name, rq.kind;
end;
$$;

-- An Enterprise member may open the file behind a company claim of any onboarded vendor or one of its roster vendors.
create or replace function private.enterprise_can_read_claim_file(p_name text)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.verification_claims c
     where c.id = private.claim_file_claim(p_name) and c.org_id = private.claim_file_org(p_name)
       and c.evidence_path = p_name and c.subject_user_id is null and c.kind not in ('dbs', 'right_to_work')
       and ((private.is_enterprise_member() and private.vendor_onboarded(c.org_id))
            or exists (select 1 from public.enterprise_vendors ev join public.memberships m on m.org_id = ev.enterprise_org_id and m.user_id = (select auth.uid())
                        where ev.vendor_org_id = c.org_id)));
$$;
