-- An Enterprise's brief is a window and a summary, not a timed list of areas.
--
-- * `preferred_end`: with `preferred_start` the Enterprise sets the visit's window (an end earlier than the start means it runs past midnight).
-- * `summary`: the Enterprise's summary of what it expects across the facility. The vendor designs how the work is delivered (its work schedule)
--   and the Enterprise and the crew read that plan in the app.
-- * `private.schedule_minutes` (visit length, planned time shared out when Duly derives a schedule, expected minutes in the measures) is the
--   window when both times are set; otherwise the sum of the areas' minutes, as before. Other buyers' briefs set no end, so nothing changes for them.
alter table public.brief_versions
  add column preferred_end time,
  add column summary text check (summary is null or length(summary) <= 4000),
  add constraint brief_versions_window_check check (preferred_end is null or (preferred_start is not null and preferred_end <> preferred_start));

create or replace function private.schedule_minutes(p_brief uuid, p_version integer)
returns numeric language sql stable security definer set search_path = ''
as $$
  select case
    when bv.preferred_start is not null and bv.preferred_end is not null then
      (case when bv.preferred_end > bv.preferred_start
            then extract(epoch from (bv.preferred_end - bv.preferred_start))
            else extract(epoch from (bv.preferred_end - bv.preferred_start)) + 86400 end) / 60
    else coalesce((select sum(coalesce((a ->> 'minutes')::numeric, 0))
                     from jsonb_array_elements(bv.schedule) sec, jsonb_array_elements(sec -> 'areas') a), 0)
  end
  from public.brief_versions bv
  where bv.brief_id = p_brief and bv.version = p_version;
$$;
