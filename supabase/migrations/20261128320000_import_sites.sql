-- Import an Enterprise's sites from a file.
--
-- `import_sites` takes rows [{line, name, address_line1, town, postcode, lat, lng, access_notes, geofence_m}] read in the browser (which also looks up
-- each postcode for its coordinates, because the on-site check needs them), checks every row, and saves them all or, if any row is wrong, none, saying which
-- line and why. A check-only run (the default) saves nothing. Only an Enterprise's owner or approvers (or Duly) may use it, only for that Enterprise, at
-- most 200 rows at a time. A site already there with the same name and postcode, or the same twice in the file, is refused rather than duplicated.
-- Contracts are not imported: a contract needs a brief and an accepted work schedule, which no file can stand in for.

create function public.import_sites(p_org uuid, p_rows jsonb, p_dry_run boolean default true)
returns table (line integer, ok boolean, message text)
language plpgsql security definer set search_path = ''
as $$
declare
  x jsonb; v_line integer; v_name text; v_pc text; v_lat numeric; v_lng numeric; v_geo integer; v_key text; v_seen text[] := '{}'; v_bad boolean := false;
  v_rows jsonb := '[]'::jsonb;
begin
  if not (private.has_org_role(p_org, array['owner', 'approver']::public.member_role[]) or private.is_platform_admin()) then
    raise exception 'Only the Enterprise''s owner or approvers can import sites';
  end if;
  if not private.is_enterprise(p_org) then raise exception 'That is not an Enterprise'; end if;
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then raise exception 'There are no rows to import'; end if;
  if jsonb_array_length(p_rows) > 200 then raise exception 'Import at most 200 sites at a time'; end if;
  for x in select * from jsonb_array_elements(p_rows) loop
    line := coalesce((x ->> 'line')::integer, 0); ok := false;
    v_name := trim(coalesce(x ->> 'name', ''));
    v_pc := upper(regexp_replace(trim(coalesce(x ->> 'postcode', '')), '\s+', ' ', 'g'));
    begin
      v_lat := (x ->> 'lat')::numeric; v_lng := (x ->> 'lng')::numeric;
    exception when others then v_lat := null; v_lng := null;
    end;
    begin
      v_geo := coalesce(nullif(trim(coalesce(x ->> 'geofence_m', '')), '')::integer, 150);
    exception when others then v_geo := -1;
    end;
    v_key := lower(v_name) || '|' || lower(v_pc);
    if v_name = '' then message := 'The site needs a name';
    elsif length(v_name) > 120 then message := 'The name is too long (at most 120 characters)';
    elsif v_pc = '' then message := 'The site needs a postcode';
    elsif length(v_pc) > 12 then message := 'That postcode is too long';
    elsif v_lat is null or v_lng is null or v_lat not between -90 and 90 or v_lng not between -180 and 180 then
      message := format('Could not place the postcode "%s": check it is a real one', left(v_pc, 12));
    elsif v_geo not between 25 and 2000 then message := 'The on-site distance must be a whole number of metres from 25 to 2000';
    elsif length(coalesce(x ->> 'access_notes', '')) > 500 then message := 'The access notes are too long (at most 500 characters)';
    elsif length(coalesce(x ->> 'address_line1', '')) > 200 or length(coalesce(x ->> 'town', '')) > 100 then message := 'The address or town is too long';
    elsif v_key = any (v_seen) then message := 'This site is repeated in the file (same name and postcode)';
    elsif exists (select 1 from public.sites s where s.org_id = p_org and lower(trim(s.name)) = lower(v_name) and upper(regexp_replace(trim(coalesce(s.postcode, '')), '\s+', ' ', 'g')) = v_pc) then
      message := 'You already have a site with this name and postcode';
    else
      ok := true; message := 'Ready'; v_seen := v_seen || v_key;
      v_rows := v_rows || jsonb_build_object('name', v_name, 'address_line1', nullif(trim(coalesce(x ->> 'address_line1', '')), ''), 'town', nullif(trim(coalesce(x ->> 'town', '')), ''),
                                             'postcode', v_pc, 'lat', round(v_lat, 6), 'lng', round(v_lng, 6), 'access_notes', nullif(trim(coalesce(x ->> 'access_notes', '')), ''), 'geofence_m', v_geo);
    end if;
    if not ok then v_bad := true; end if;
    return next;
  end loop;
  if not p_dry_run and not v_bad then
    insert into public.sites (org_id, name, address_line1, town, postcode, lat, lng, access_notes, geofence_m)
    select p_org, r ->> 'name', r ->> 'address_line1', r ->> 'town', r ->> 'postcode', (r ->> 'lat')::numeric, (r ->> 'lng')::numeric, r ->> 'access_notes', (r ->> 'geofence_m')::integer
      from jsonb_array_elements(v_rows) r;
  end if;
  return;
end;
$$;

revoke all on function public.import_sites(uuid, jsonb, boolean) from public, anon;
grant execute on function public.import_sites(uuid, jsonb, boolean) to authenticated;
