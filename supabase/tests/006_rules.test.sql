-- Tests for 006_rules.sql. Run through run.sh. Fake data only.
-- Everything happens in one transaction that is rolled back at the end.
-- The seeded values themselves are checked by compare_rules.mjs.

begin;

-- ---------------------------------------------------------------
-- Helpers (temporary, same as in the 005 test)
-- ---------------------------------------------------------------
create function pg_temp.ok(condition boolean, label text) returns void
language plpgsql as $$
begin
  if condition is not true then
    raise exception 'FAILED: %', label;
  end if;
  raise notice 'ok - %', label;
end $$;

-- The statement must fail with exactly this error on exactly this constraint.
create function pg_temp.refused(statement text, want_state text, want_constraint text, label text)
returns void
language plpgsql as $$
declare
  got_state text := 'no error';
  got_constraint text := '';
begin
  begin
    execute statement;
  exception when others then
    get stacked diagnostics got_state = returned_sqlstate, got_constraint = constraint_name;
  end;
  if got_state <> want_state or got_constraint <> want_constraint then
    raise exception 'FAILED: % (wanted % on %, got % on %)',
      label, want_state, want_constraint, got_state, got_constraint;
  end if;
  raise notice 'ok - refused: %', label;
end $$;

-- Run the statement as a role; it must fail with "permission denied".
create function pg_temp.denied(as_role text, statement text) returns void
language plpgsql as $$
declare
  got_state text := 'no error';
begin
  begin
    perform set_config('role', as_role, true);
    execute statement;
  exception when others then
    got_state := sqlstate;
  end;
  perform set_config('role', 'none', true);
  if got_state <> '42501' then
    raise exception 'FAILED: % must be denied: % (got %)', as_role, statement, got_state;
  end if;
  raise notice 'ok - % denied: %', as_role, statement;
end $$;

-- Copy every row of version 1 into a new draft.
create function pg_temp.copy_v1(target integer) returns void
language plpgsql as $$
declare
  t text;
begin
  insert into public.rule_sets (version, label) values (target, 'Test copy');
  foreach t in array array['rule_groups', 'rule_categories', 'rule_activities', 'rule_criteria'] loop
    execute format(
      'insert into public.%1$I select (jsonb_populate_record(r, jsonb_build_object(''rule_set_version'', $1))).* '
      'from public.%1$I r where r.rule_set_version = 1', t) using target;
  end loop;
end $$;

-- ---------------------------------------------------------------
-- RLS and privileges
-- ---------------------------------------------------------------
do $$
declare
  r text;
  t text;
  f text;
  seen bigint;
begin
  foreach t in array array['rule_sets', 'rule_groups', 'rule_categories', 'rule_activities', 'rule_criteria', 'rule_assignments'] loop
    perform pg_temp.ok((select relrowsecurity from pg_class where oid = ('public.' || t)::regclass), 'RLS enabled on ' || t);
    perform pg_temp.ok(
      (select count(*) > 0 and bool_and(polcmd = 'r' and polroles = array['authenticated'::regrole::oid])
       from pg_policy where polrelid = ('public.' || t)::regclass),
      'the only policies on ' || t || ' are for reading, for signed-in users');
    foreach r in array array['anon'] loop
      -- A comma list means "any of these".
      perform pg_temp.ok(
        not has_table_privilege(r, 'public.' || t,
          'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
        and not has_any_column_privilege(r, 'public.' || t, 'SELECT, INSERT, UPDATE, REFERENCES'),
        r || ' has no privilege on ' || t);
      perform pg_temp.denied(r, 'select * from public.' || t);
    end loop;
    -- Since 009 a signed-in user may read, within the policies, and nothing else.
    perform pg_temp.ok(has_table_privilege('authenticated', 'public.' || t, 'SELECT'), 'authenticated may read ' || t);
    perform pg_temp.ok(
      not has_table_privilege('authenticated', 'public.' || t,
        'INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
      and not has_any_column_privilege('authenticated', 'public.' || t, 'INSERT, UPDATE, REFERENCES'),
      'authenticated has no other privilege on ' || t);
    perform set_config('role', 'authenticated', true);
    execute 'select count(*) from public.' || t into seen;
    perform set_config('role', 'none', true);
    perform pg_temp.ok(seen = 0, 'without a sign-in there are 0 rows in ' || t);
  end loop;

  perform pg_temp.denied('anon', 'select public.rule_set_for_admission_year(2024)');
  perform pg_temp.denied('service_role', 'select public.rule_set_for_admission_year(2024)');
  perform pg_temp.ok(has_function_privilege('authenticated', 'public.rule_set_for_admission_year(integer)', 'EXECUTE'),
    'authenticated can execute the lookup function');

  foreach f in array array['guard_rule_set()', 'guard_rule_row()', 'refuse_rule_truncate()', 'guard_rule_assignment()'] loop
    foreach r in array array['anon', 'authenticated', 'service_role'] loop
      perform pg_temp.ok(not has_function_privilege(r, 'public.' || f, 'EXECUTE'), r || ' cannot execute ' || f);
    end loop;
  end loop;

  perform pg_temp.ok(
    (select bool_and(p.prosecdef and p.proconfig = array['search_path=""'])
     from pg_proc p
     where p.oid in ('public.rule_set_for_admission_year(integer)'::regprocedure,
                     'public.guard_rule_set()'::regprocedure,
                     'public.guard_rule_row()'::regprocedure,
                     'public.guard_rule_assignment()'::regprocedure)),
    'the functions that read rule tables are SECURITY DEFINER with an empty search_path');
end $$;

-- ---------------------------------------------------------------
-- After the migrations ran twice
-- ---------------------------------------------------------------
do $$ begin
  perform pg_temp.ok((select count(*) = 1 from public.rule_sets), 'one rule set after running twice');
  perform pg_temp.ok((select status = 'published' and published_at is not null from public.rule_sets where version = 1), 'version 1 is published');
  perform pg_temp.ok((select count(*) = 1 and bool_and(admission_year is null and rule_set_version = 1) from public.rule_assignments), 'version 1 is the only assignment, as the default');
end $$;

-- ---------------------------------------------------------------
-- A published rule set is frozen (all 23514 on rule_set_frozen)
-- ---------------------------------------------------------------
insert into public.rule_sets (version, label) values (2, 'Small draft');
insert into public.rule_groups values (2, 'g', 'Group', 40, 1);
insert into public.rule_categories (rule_set_version, id, label, cap, display_order) values (2, 'c', 'Category', 20, 1);
insert into public.rule_activities (rule_set_version, category_id, id, label, cap, display_order) values (2, 'c', 'a', 'Activity', 20, 1);
insert into public.rule_criteria (rule_set_version, category_id, activity_id, id, label, point_type, points, display_order) values (2, 'c', 'a', 'k', 'Criteria', 'fixed', 10, 1);

do $$
declare
  s record;
  t text;
begin
  for s in select * from (values
    ('update public.rule_sets set label = ''x'' where version = 1', 'update the set'),
    ('update public.rule_sets set status = ''draft'', published_at = null where version = 1', 'set back to draft'),
    ('delete from public.rule_sets where version = 1', 'delete the set'),
    ('insert into public.rule_groups values (1, ''x'', ''X'', 10, 99)', 'insert a group'),
    ('insert into public.rule_categories (rule_set_version, id, label, cap, display_order) values (1, ''x'', ''X'', 20, 99)', 'insert a category'),
    ('insert into public.rule_activities (rule_set_version, category_id, id, label, cap, display_order) values (1, ''health'', ''x'', ''X'', 20, 99)', 'insert an activity'),
    ('insert into public.rule_criteria (rule_set_version, category_id, activity_id, id, label, point_type, points, display_order) values (1, ''health'', ''walkathon'', ''x'', ''X'', ''fixed'', 10, 99)', 'insert a criteria'),
    ('update public.rule_criteria set points = 19 where rule_set_version = 1 and id = ''core''', 'change points'),
    ('update public.rule_criteria set retired = true where rule_set_version = 1', 'retire criteria')
  ) as v(statement, label) loop
    perform pg_temp.refused(s.statement, '23514', 'rule_set_frozen', 'published set: ' || s.label);
  end loop;

  foreach t in array array['rule_groups', 'rule_categories', 'rule_activities', 'rule_criteria'] loop
    perform pg_temp.refused(format('update public.%I set label = ''x'' where rule_set_version = 1', t),
      '23514', 'rule_set_frozen', 'published set: update ' || t);
    perform pg_temp.refused(format('delete from public.%I where rule_set_version = 1', t),
      '23514', 'rule_set_frozen', 'published set: delete from ' || t);
    perform pg_temp.refused(format('update public.%I set rule_set_version = 1 where rule_set_version = 2', t),
      '23514', 'rule_set_frozen', 'published set: move in, ' || t);
    perform pg_temp.refused(format('update public.%I set rule_set_version = 2 where rule_set_version = 1', t),
      '23514', 'rule_set_frozen', 'published set: move out, ' || t);
    perform pg_temp.refused(format('truncate public.%I cascade', t),
      '23514', 'rule_set_frozen', 'truncate ' || t);
  end loop;
  perform pg_temp.refused('truncate public.rule_sets cascade', '23514', 'rule_set_frozen', 'truncate rule_sets');

  perform pg_temp.refused('insert into public.rule_sets (version, label, status, published_at) values (9, ''X'', ''published'', now())',
    '23514', 'rule_set_starts_as_draft', 'adding a set that is already published');
end $$;

-- ---------------------------------------------------------------
-- Bad criteria rows are refused
-- ---------------------------------------------------------------
do $$
declare
  s record;
begin
  for s in select * from (values
    ('fixed',    'null, null, null, null, 1, ''up_to_max''',        'rule_criteria_fields_fit_type', 'fixed without points'),
    ('fixed',    '10, 2, null, null, 1, ''up_to_max''',             'rule_criteria_fields_fit_type', 'fixed with points per unit'),
    ('fixed',    '10, null, ''days'', null, 1, ''up_to_max''',      'rule_criteria_fields_fit_type', 'fixed with a unit'),
    ('fixed',    '10, null, null, 1, 1, ''up_to_max''',             'rule_criteria_fields_fit_type', 'fixed with minimum units'),
    ('assessed', 'null, null, null, null, 1, ''up_to_max''',        'rule_criteria_fields_fit_type', 'assessed without a ceiling'),
    ('assessed', '20, 2, ''days'', 1, 1, ''up_to_max''',            'rule_criteria_fields_fit_type', 'assessed with unit fields'),
    ('assessed', '20, null, null, null, 1, ''fixed''',              'rule_criteria_assessed_not_fixed', 'assessed with award mode fixed'),
    ('perUnit',  '10, 2, ''days'', 1, 1, ''up_to_max''',            'rule_criteria_fields_fit_type', 'perUnit with points'),
    ('perUnit',  'null, null, ''days'', 1, 1, ''up_to_max''',       'rule_criteria_fields_fit_type', 'perUnit without points per unit'),
    ('perUnit',  'null, 2, null, 1, 1, ''up_to_max''',              'rule_criteria_fields_fit_type', 'perUnit without a unit'),
    ('perUnit',  'null, 2, ''days'', null, 1, ''up_to_max''',       'rule_criteria_fields_fit_type', 'perUnit without minimum units'),
    ('perUnit',  'null, 2, ''  '', 1, 1, ''up_to_max''',            'rule_criteria_unit_not_blank', 'blank unit'),
    ('perUnit',  'null, 2, ''days'', 0, 1, ''up_to_max''',          'rule_criteria_min_units_positive', 'minimum units of 0'),
    ('perUnit',  'null, 0.00001, ''days'', 1, 1, ''up_to_max''',    'rule_criteria_points_per_unit_range', 'points per unit too fine'),
    ('bonus',    '10, null, null, null, 1, ''up_to_max''',          'rule_criteria_point_type_known', 'unknown point type'),
    ('fixed',    '0, null, null, null, 1, ''up_to_max''',           'rule_criteria_points_range', 'zero points'),
    ('fixed',    '10.25, null, null, null, 1, ''up_to_max''',       'rule_criteria_points_range', 'points finer than 0.1'),
    ('fixed',    '''NaN'', null, null, null, 1, ''up_to_max''',     'rule_criteria_points_range', 'points that are not a number'),
    ('fixed',    '10, null, null, null, 0, ''up_to_max''',          'rule_criteria_step_range', 'step of 0'),
    ('fixed',    '10, null, null, null, 0.25, ''up_to_max''',       'rule_criteria_step_range', 'step finer than 0.1'),
    ('fixed',    '10, null, null, null, 1, ''lowest''',             'rule_criteria_award_mode_known', 'unknown award mode')
  ) as v(point_type, fields, want_constraint, label) loop
    perform pg_temp.refused(
      format('insert into public.rule_criteria (rule_set_version, category_id, activity_id, id, label, display_order, '
             'point_type, points, points_per_unit, unit, min_units, step, award_mode) '
             'values (2, ''c'', ''a'', ''bad'', ''Bad'', 2, %L, %s)', s.point_type, s.fields),
      '23514', s.want_constraint, s.label);
  end loop;

  perform pg_temp.refused('update public.rule_criteria set step = null where rule_set_version = 2',
    '23502', '', 'missing step');
  perform pg_temp.refused('update public.rule_categories set group_id = ''nope'' where rule_set_version = 2',
    '23503', 'rule_categories_group_fkey', 'unknown group');
end $$;

-- ---------------------------------------------------------------
-- A draft can be edited, but not assigned
-- ---------------------------------------------------------------
update public.rule_sets set label = 'Edited draft' where version = 2;
update public.rule_criteria set points = 12.5, award_mode = 'fixed' where rule_set_version = 2;
insert into public.rule_criteria (rule_set_version, category_id, activity_id, id, label, point_type, points_per_unit, unit, min_units, step, display_order)
  values (2, 'c', 'a', 'per_day', 'Per day', 'perUnit', 0.5, 'days', 1, 0.5, 2);
update public.rule_categories set group_id = 'g' where rule_set_version = 2;

do $$ begin
  perform pg_temp.ok((select points = 12.5 and award_mode = 'fixed' from public.rule_criteria where rule_set_version = 2 and id = 'k'), 'a draft row can be changed');
  perform pg_temp.ok((select count(*) = 2 from public.rule_criteria where rule_set_version = 2), 'a draft row can be added');

  perform pg_temp.refused('insert into public.rule_assignments (admission_year, rule_set_version) values (2024, 2)',
    '23514', 'rule_assignments_published_only', 'assigning a draft');
  perform pg_temp.refused('update public.rule_assignments set rule_set_version = 2',
    '23514', 'rule_assignments_published_only', 'pointing the default at a draft');
  perform pg_temp.refused('insert into public.rule_assignments (admission_year, rule_set_version) values (2024, 99)',
    '23503', 'rule_assignments_rule_set_version_fkey', 'assigning an unknown version');

  perform pg_temp.refused('update public.rule_sets set status = ''published'' where version = 2',
    '23514', 'rule_set_keeps_ids', 'publishing a set that has none of the published ids');
end $$;

delete from public.rule_criteria where rule_set_version = 2;
delete from public.rule_activities where rule_set_version = 2;
delete from public.rule_categories where rule_set_version = 2;
delete from public.rule_groups where rule_set_version = 2;
delete from public.rule_sets where version = 2;

do $$ begin
  perform pg_temp.ok(not exists (select 1 from public.rule_sets where version = 2), 'a draft can be deleted');
end $$;

-- ---------------------------------------------------------------
-- Ids are permanent
-- ---------------------------------------------------------------
do $$ begin perform pg_temp.copy_v1(3); end $$;

do $$
declare
  publish constant text := 'update public.rule_sets set status = ''published'', published_at = now() where version = 3';
  kept public.rule_criteria;
begin
  perform pg_temp.ok((select count(*) = 46 from public.rule_criteria where rule_set_version = 3), 'version 1 can be copied into a draft');
  perform pg_temp.refused('update public.rule_sets set status = ''published'' where version = 3',
    '23514', 'rule_sets_published_at_matches', 'publishing without a date');

  -- volunteer also exists in fest_utsav: the full key must be compared.
  delete from public.rule_criteria
    where rule_set_version = 3 and category_id = 'fest_phaseshift' and id = 'volunteer'
    returning * into kept;
  perform pg_temp.refused(publish, '23514', 'rule_set_keeps_ids', 'publishing a draft that drops a criteria');

  kept.retired := true;
  insert into public.rule_criteria select kept.*;

  -- An activity or category without criteria is noticed too.
  delete from public.rule_criteria where rule_set_version = 3 and category_id = 'health';
  delete from public.rule_activities where rule_set_version = 3 and category_id = 'health';
  perform pg_temp.refused(publish, '23514', 'rule_set_keeps_ids', 'publishing a draft that drops an activity');
  delete from public.rule_categories where rule_set_version = 3 and id = 'health';
  perform pg_temp.refused(publish, '23514', 'rule_set_keeps_ids', 'publishing a draft that drops a category');

  insert into public.rule_categories
    select (jsonb_populate_record(c, '{"rule_set_version": 3}')).* from public.rule_categories c
    where c.rule_set_version = 1 and c.id = 'health';
  insert into public.rule_activities
    select (jsonb_populate_record(a, '{"rule_set_version": 3}')).* from public.rule_activities a
    where a.rule_set_version = 1 and a.category_id = 'health';
  insert into public.rule_criteria
    select (jsonb_populate_record(k, '{"rule_set_version": 3}')).* from public.rule_criteria k
    where k.rule_set_version = 1 and k.category_id = 'health';

  execute publish;
  perform pg_temp.ok(
    (select status = 'published' from public.rule_sets where version = 3)
    and (select retired from public.rule_criteria where rule_set_version = 3 and category_id = 'fest_phaseshift' and id = 'volunteer'),
    'the same draft with the criteria kept and retired can be published');
  perform pg_temp.refused('update public.rule_criteria set retired = false where rule_set_version = 3',
    '23514', 'rule_set_frozen', 'editing the draft after it was published');
end $$;

-- ---------------------------------------------------------------
-- Points must fit under their caps when publishing
-- ---------------------------------------------------------------
do $$
declare
  publish constant text := 'update public.rule_sets set status = ''published'', published_at = now() where version = ';
begin
  perform pg_temp.copy_v1(4);

  update public.rule_criteria set points = 20.1
    where rule_set_version = 4 and category_id = 'national_events' and id = 'winner';
  perform pg_temp.refused(publish || 4, '23514', 'rule_set_fits_caps', 'publishing a fixed value above its activity cap');
  update public.rule_criteria set points = 20
    where rule_set_version = 4 and category_id = 'national_events' and id = 'winner';

  update public.rule_criteria set points = 6
    where rule_set_version = 4 and category_id = 'dept_seminar_organizing';
  perform pg_temp.refused(publish || 4, '23514', 'rule_set_fits_caps', 'publishing an assessed ceiling above its activity cap');
  update public.rule_criteria set points = 5
    where rule_set_version = 4 and category_id = 'dept_seminar_organizing';

  update public.rule_activities set cap = 21 where rule_set_version = 4 and category_id = 'health';
  perform pg_temp.refused(publish || 4, '23514', 'rule_set_fits_caps', 'publishing an activity cap above its category cap');
  update public.rule_activities set cap = 20 where rule_set_version = 4 and category_id = 'health';

  -- The draft now has the values of version 1 again.
  execute publish || 4;
  perform pg_temp.ok((select status = 'published' from public.rule_sets where version = 4), 'the values of version 1 pass the cap checks');

  perform pg_temp.copy_v1(5);
  update public.rule_criteria set points_per_unit = 50 where rule_set_version = 5 and category_id = 'health';
  execute publish || 5;
  perform pg_temp.ok((select status = 'published' from public.rule_sets where version = 5), 'perUnit rows are exempt from the cap check');
end $$;

-- ---------------------------------------------------------------
-- Assignments and the lookup function
-- ---------------------------------------------------------------
insert into public.rule_assignments (admission_year, rule_set_version) values (2024, 3);

do $$
declare
  y2024 integer;
  y2025 integer;
begin
  perform pg_temp.refused('insert into public.rule_assignments (admission_year, rule_set_version) values (null, 3)',
    '23505', 'rule_assignments_one_default_idx', 'second default');
  perform pg_temp.refused('insert into public.rule_assignments (admission_year, rule_set_version) values (2024, 1)',
    '23505', 'rule_assignments_year_key', 'second row for one year');

  -- As a signed-in user, who cannot read the tables.
  perform set_config('role', 'authenticated', true);
  y2024 := public.rule_set_for_admission_year(2024);
  y2025 := public.rule_set_for_admission_year(2025);
  perform set_config('role', 'none', true);
  perform pg_temp.ok(y2024 = 3, 'the lookup gives the version of the year');
  perform pg_temp.ok(y2025 = 1, 'the lookup falls back to the default');
  perform pg_temp.ok(public.rule_set_for_admission_year(null) = 1, 'an unknown year gives the default');

  delete from public.rule_assignments where admission_year is null;
  perform pg_temp.ok(public.rule_set_for_admission_year(2025) is null, 'no default gives null');
end $$;

rollback;
