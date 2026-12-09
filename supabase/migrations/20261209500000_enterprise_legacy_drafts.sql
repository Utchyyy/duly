-- Older Enterprise drafts carried a timed list of areas. An Enterprise's brief is now a summary of expectations and a visit window, and its editor
-- hides areas, so an old draft's areas were invisible to the person writing it while still shaping the checklist Duly derives. This folds every
-- UNLOCKED Enterprise draft into the new shape: its areas and standards (no minutes) go into the summary, and the schedule is emptied.
-- A locked version is a record the contract rests on, so it is left exactly as it is, and Duly still builds a schedule from its areas if the vendor
-- sends none (`accept_quote`, `private.derive_work_schedule`).

create function private.schedule_summary(p_schedule jsonb)
returns text language sql immutable set search_path = ''
as $f$
  select coalesce(string_agg(
           trim(coalesce(nullif(trim(s ->> 'name'), ''), 'Areas')) || ': ' || trim(coalesce(a ->> 'name', 'Area'))
           || coalesce((select ' (' || string_agg(trim(t ->> 'text'), '; ' order by tord) || ')'
                          from jsonb_array_elements(case when jsonb_typeof(a -> 'standards') = 'array' then a -> 'standards' else '[]'::jsonb end) with ordinality as z (t, tord)
                         where coalesce(trim(t ->> 'text'), '') <> ''), ''),
           E'\n' order by sord, aord), '')
  from jsonb_array_elements(case when jsonb_typeof(p_schedule) = 'array' then p_schedule else '[]'::jsonb end) with ordinality as x (s, sord),
       jsonb_array_elements(case when jsonb_typeof(s -> 'areas') = 'array' then s -> 'areas' else '[]'::jsonb end) with ordinality as y (a, aord);
$f$;

create function private.fold_legacy_enterprise_drafts()
returns integer language plpgsql security definer set search_path = ''
as $$
declare n integer;
begin
  update public.brief_versions bv
     set summary = left(case when coalesce(trim(bv.summary), '') = '' then private.schedule_summary(bv.schedule)
                             else trim(bv.summary) || E'\n\nAreas from the earlier draft:\n' || private.schedule_summary(bv.schedule) end, 4000),
         schedule = '[]'::jsonb
   where bv.locked_at is null
     and exists (select 1 from public.briefs b where b.id = bv.brief_id and private.is_enterprise(b.buyer_org_id))
     and exists (select 1 from jsonb_array_elements(case when jsonb_typeof(bv.schedule) = 'array' then bv.schedule else '[]'::jsonb end) s,
                              jsonb_array_elements(case when jsonb_typeof(s -> 'areas') = 'array' then s -> 'areas' else '[]'::jsonb end) a);
  get diagnostics n = row_count;
  return n;
end;
$$;
revoke execute on function private.schedule_summary(jsonb), private.fold_legacy_enterprise_drafts() from public, anon, authenticated;

select private.fold_legacy_enterprise_drafts();
