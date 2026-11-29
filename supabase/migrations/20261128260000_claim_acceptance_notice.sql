-- Tell a vendor when an Enterprise accepts one of its claims, as it already does when one is rejected.
--
-- Until now an acceptance sent nothing, so a vendor learnt a claim was accepted only by opening Pro > Verification. Now the vendor's admin and
-- dispatcher staff get an inbox note (and an email unless they mute the "verification" category) naming the Enterprise and the kind of claim and
-- linking to Verification. It carries no free text from the Enterprise. One note for each acceptance: accepting again after a fresh review
-- notifies again. A problem here is only a warning and never stops the Enterprise's decision.

create or replace function private.notify_claim_rejection()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare c public.verification_claims;
begin
  begin
    if new.decision in ('accepted', 'rejected') and (tg_op = 'INSERT' or (old.decision, old.reviewed_at) is distinct from (new.decision, new.reviewed_at)) then
      select * into c from public.verification_claims where id = new.claim_id;
      if found and c.subject_user_id is null then
        if new.decision = 'rejected' then
          perform private.notify_org(c.org_id, array['vendor_admin', 'dispatcher']::public.member_role[], 'verification', 'claim_rejected_by_enterprise',
            format('%s rejected a claim', private.org_name(new.enterprise_org_id)),
            format('%s did not accept your %s claim. Open Verification to see why and send it again.', private.org_name(new.enterprise_org_id), private.claim_kind_text(c.kind)),
            '/pro/verification', 'claim-ent-rej:' || new.id || ':' || extract(epoch from new.reviewed_at)::bigint);
        else
          perform private.notify_org(c.org_id, array['vendor_admin', 'dispatcher']::public.member_role[], 'verification', 'claim_accepted_by_enterprise',
            format('%s accepted a claim', private.org_name(new.enterprise_org_id)),
            format('%s accepted your %s claim.', private.org_name(new.enterprise_org_id), private.claim_kind_text(c.kind)),
            '/pro/verification', 'claim-ent-acc:' || new.id || ':' || extract(epoch from new.reviewed_at)::bigint);
        end if;
      end if;
    end if;
  exception when others then
    raise warning 'notification (claim review) failed: %', sqlerrm;
  end;
  return null;
end;
$$;
