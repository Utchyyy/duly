-- Hoovering is a cleaning method of its own (carpets, mats), beside scrub, wash, clean and mop.
-- The shape check is otherwise as before.
create or replace function private.validate_work_schedule(p_plan jsonb, p_legend jsonb, p_complete boolean)
returns void language plpgsql immutable set search_path = ''
as $$
declare
  s jsonb; ss jsonb; a jsonb; k text; v text; ids text[] := '{}'; v_id text; n integer := 0; used text[] := '{}';
  methods constant text[] := array['scrub', 'wash', 'clean', 'mop', 'hoover'];
  weekdays constant text[] := array['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
begin
  if jsonb_typeof(p_plan) <> 'object' or jsonb_typeof(p_plan -> 'sections') <> 'array' then raise exception 'The work schedule is not in the right shape'; end if;
  if octet_length(p_plan::text) > 400000 then raise exception 'The work schedule is too large'; end if;
  if jsonb_typeof(p_legend) <> 'object' then raise exception 'The method times are not in the right shape'; end if;
  for k in select jsonb_object_keys(p_legend) loop
    if k <> all (methods) then raise exception 'Unknown cleaning method %', k; end if;
    if p_legend -> k ->> 'minutes' is not null and ((p_legend -> k ->> 'minutes') !~ '^[0-9]+$' or (p_legend -> k ->> 'minutes')::integer > 600) then
      raise exception 'Minutes for % must be a whole number up to 600', k;
    end if;
  end loop;
  for s in select * from jsonb_array_elements(p_plan -> 'sections') loop
    if coalesce(length(trim(s ->> 'name')), 0) not between 1 and 120 then raise exception 'Every section needs a name'; end if;
    for ss in select * from jsonb_array_elements(coalesce(s -> 'subsections', '[]')) loop
      if coalesce(length(trim(ss ->> 'name')), 0) not between 1 and 120 then raise exception 'Every sub-section needs a name'; end if;
      for a in select * from jsonb_array_elements(coalesce(ss -> 'areas', '[]')) loop
        v_id := a ->> 'id';
        if coalesce(length(v_id), 0) not between 1 and 60 then raise exception 'Every cleaning area needs an id'; end if;
        if v_id = any (ids) then raise exception 'Cleaning area ids must be unique'; end if;
        ids := ids || v_id; n := n + 1;
        if coalesce(length(trim(a ->> 'name')), 0) not between 1 and 200 then raise exception 'Every cleaning area needs a name'; end if;
        if jsonb_typeof(coalesce(a -> 'days', '{}')) <> 'object' then raise exception 'Days are not in the right shape'; end if;
        for k in select jsonb_object_keys(coalesce(a -> 'days', '{}')) loop
          if k <> all (weekdays) then raise exception 'Unknown weekday %', k; end if;
          v := a -> 'days' ->> k;
          if v <> all (methods) then raise exception 'Unknown cleaning method %', v; end if;
          if coalesce((a ->> 'standard')::boolean, false) is not true then used := used || v; end if;
        end loop;
      end loop;
    end loop;
  end loop;
  if p_complete then
    if n = 0 then raise exception 'Add at least one cleaning area before sending the schedule'; end if;
    if array_length(used, 1) is null then raise exception 'Set a method on at least one day'; end if;
    foreach v in array (select array_agg(distinct u) from unnest(used) u) loop
      if coalesce((p_legend -> v ->> 'minutes')::integer, 0) <= 0 then raise exception 'Set the minutes for % before sending the schedule', v; end if;
    end loop;
  end if;
end;
$$;
