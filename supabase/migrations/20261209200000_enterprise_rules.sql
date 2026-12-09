-- Two rules for the Enterprise flow, enforced in the database.
--
-- 1. An Enterprise cannot accept a quote while nothing would be planned: with no price, the vendor's work schedule is what the Enterprise
--    accepts and what the crew follow. It must have been sent, unless the brief still carries timed areas Duly can build one from.
--    (Other buyers are unchanged.)
-- 2. An Enterprise's brief cannot be locked without what the Enterprise owes: a summary of expectations, at least one visit day, and a
--    start and an end time (the app asked for these already; now the database refuses without them). This applies to a brief in the
--    new shape, with no timed areas; a brief that still carries timed areas from before is measured by them and is left alone.

create or replace function public.accept_quote(p_quote uuid, p_start timestamptz)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
  v_q public.quotes;
  v_buyer uuid;
  v_site uuid;
  v_pol public.policies;
  v_minutes numeric;
  v_contract uuid;
  v_job uuid;
begin
  select q.* into v_q from public.quotes q where q.id = p_quote for update;
  if not found then raise exception 'Quote not found'; end if;
  select b.buyer_org_id, b.site_id into v_buyer, v_site from public.briefs b where b.id = v_q.brief_id;
  if not (private.has_org_role(v_buyer, array['owner', 'approver']::public.member_role[]) or private.is_platform_admin()) then
    raise exception 'Only an owner or approver can accept a quote';
  end if;
  if v_q.status <> 'submitted' then raise exception 'Only a submitted quote can be accepted'; end if;
  -- An Enterprise appoints a vendor by its work schedule (there is no price): the schedule has to have been sent first.
  -- (A brief that still carries timed areas from before lets Duly build a schedule from it, as always; this refuses only when nothing at
  -- all would be planned.)
  if (private.policy_for_org(v_buyer)).payment_model = 'external'
     and not exists (select 1 from public.work_schedules ws where ws.quote_id = p_quote and ws.status = 'submitted')
     and private.derive_work_schedule(v_q.brief_id, v_q.brief_version) is null then
    raise exception 'The vendor has not sent its work schedule yet. Ask it to build and send one before you accept.';
  end if;
  if not private.is_platform_admin() then
    if not private.vendor_meets_tier(v_buyer, v_q.vendor_org_id) then
      raise exception 'This vendor is not verified to the level your segment requires';
    end if;
    if not private.vendor_on_roster(v_buyer, v_q.vendor_org_id) then
      raise exception 'This vendor is not an active vendor on your roster';
    end if;
  end if;
  if v_q.valid_until is not null and v_q.valid_until < current_date then raise exception 'This quote has expired'; end if;
  if p_start < now() then raise exception 'Choose a start time in the future'; end if;

  v_pol := private.policy_for_org(v_buyer);
  v_minutes := greatest(private.schedule_minutes(v_q.brief_id, v_q.brief_version), 30);

  update public.quotes set status = 'accepted' where id = p_quote;
  update public.quotes set status = 'declined'
   where brief_id = v_q.brief_id and id <> p_quote and status in ('invited', 'submitted');

  insert into public.contracts (buyer_org_id, vendor_org_id, site_id, brief_id, brief_version, quote_id, status,
                                starts_on, billing, currency)
  values (v_buyer, v_q.vendor_org_id, v_site, v_q.brief_id, v_q.brief_version, p_quote, 'active',
          p_start::date, case when v_pol.payment_model = 'escrow_one_off' then 'per_job' else 'monthly' end, v_q.currency)
  returning id into v_contract;

  insert into public.jobs (buyer_org_id, vendor_org_id, site_id, brief_id, brief_version, contract_id, quote_id,
                           status, scheduled_start, scheduled_end, value, currency)
  values (v_buyer, v_q.vendor_org_id, v_site, v_q.brief_id, v_q.brief_version, v_contract, p_quote,
          'matched', p_start, p_start + make_interval(mins => v_minutes::integer), v_q.total, v_q.currency)
  returning id into v_job;

  insert into public.job_events (job_id, kind, data) values (v_job, 'status_change', jsonb_build_object('to', 'matched'));

  if v_pol.payment_model = 'escrow_one_off' then
    insert into public.payments (job_id, contract_id, kind, amount, currency, provider, status, due_at, note)
    values (v_job, v_contract, 'escrow_hold', v_q.total, v_q.currency, 'manual', 'pending', p_start,
            'Client pays into escrow before the clean');
  end if;
  return v_job;
end;
$$;

create function private.enterprise_brief_complete()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  -- A brief that still carries timed areas is the older shape: it is measured by its areas and is left alone.
  if new.locked_at is not null and old.locked_at is null
     and exists (select 1 from public.briefs b where b.id = new.brief_id and private.is_enterprise(b.buyer_org_id))
     and not (jsonb_typeof(new.schedule) = 'array' and exists (
       select 1 from jsonb_array_elements(new.schedule) sec, jsonb_array_elements(case when jsonb_typeof(sec -> 'areas') = 'array' then sec -> 'areas' else '[]'::jsonb end) a)) then
    if coalesce(length(trim(new.summary)), 0) = 0 then raise exception 'Describe what you expect across the facility before you lock the brief'; end if;
    if new.preferred_days is null or cardinality(new.preferred_days) = 0 then raise exception 'Pick the days the visits happen before you lock the brief'; end if;
    if new.preferred_start is null or new.preferred_end is null then raise exception 'Set the start and end time of each visit before you lock the brief'; end if;
  end if;
  return new;
end;
$$;
create trigger brief_versions_enterprise_complete before update of locked_at on public.brief_versions
  for each row execute function private.enterprise_brief_complete();
revoke execute on function private.enterprise_brief_complete() from public, anon, authenticated;
