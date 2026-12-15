-- Hoover is a method beside scrub, wash, clean and mop; other words are still refused.
do $$
declare p jsonb := '{"sections":[{"id":"s","name":"Gym","subsections":[{"id":"g","name":"Floor","areas":[{"id":"a","name":"Carpets","days":{"mon":"hoover"}}]}]}]}';
begin
  perform private.validate_work_schedule(p, '{"hoover":{"minutes":4}}', true);
  perform tests.ok(true, 'a plan using hoover with its minutes is accepted');
  perform tests.throws(format('select private.validate_work_schedule(%L::jsonb, %L::jsonb, true)', p, '{}'), '%Set the minutes for hoover%', 'hoover needs its minutes before the schedule is sent');
  perform tests.throws(format('select private.validate_work_schedule(%L::jsonb, %L::jsonb, false)', replace(p::text, 'hoover', 'polish'), '{}'), '%Unknown cleaning method polish%', 'an unknown method is still refused');
  perform tests.throws(format('select private.validate_work_schedule(%L::jsonb, %L::jsonb, false)', p, '{"vacuum":{"minutes":4}}'), '%Unknown cleaning method vacuum%', 'and so is an unknown legend key');
end $$;
