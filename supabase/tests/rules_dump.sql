-- Prints rule set version 1 as one JSON object for compare_rules.mjs.
-- Whole rows are dumped, so a new column shows up in the comparison.
select jsonb_build_object(
  'set', (select to_jsonb(s) - array['label', 'published_at', 'created_at']
          from public.rule_sets s where s.version = 1),
  'groups', (select jsonb_agg(to_jsonb(g)) from public.rule_groups g where g.rule_set_version = 1),
  'categories', (select jsonb_agg(to_jsonb(c)) from public.rule_categories c where c.rule_set_version = 1),
  'activities', (select jsonb_agg(to_jsonb(a)) from public.rule_activities a where a.rule_set_version = 1),
  'criteria', (select jsonb_agg(to_jsonb(k)) from public.rule_criteria k where k.rule_set_version = 1)
);
