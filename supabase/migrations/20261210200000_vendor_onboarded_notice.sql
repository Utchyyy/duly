-- Tell a vendor, once, when Duly onboards it: what that opens up and that document openings are recorded. Carries nothing Duly typed (the onboarding
-- note is internal) and names no Enterprise. Switching it off and on again tells it again (the key includes the time).
create function private.notify_vendor_onboarded()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  begin
    perform private.notify_org(new.vendor_org_id, array['vendor_admin', 'dispatcher']::public.member_role[], 'verification', 'vendor_onboarded',
      'Duly has onboarded you',
      'Enterprises on Duly can now find you in their vendor directory, open the company documents you attach to your claims, accept or reject them, and add you to their roster. Each time an Enterprise opens one of your documents it is recorded, and Verification shows you which Enterprise and when. Keep your claims and documents up to date.',
      '/pro/verification', 'onboarded:' || new.vendor_org_id || ':' || extract(epoch from new.onboarded_at)::bigint);
  exception when others then
    raise warning 'notification (onboarded) failed: %', sqlerrm;
  end;
  return null;
end;
$$;
create trigger vendor_onboarding_notify after insert on public.vendor_onboarding
  for each row execute function private.notify_vendor_onboarded();
revoke execute on function private.notify_vendor_onboarded() from public, anon, authenticated;
