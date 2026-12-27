-- Tests for 008_points.sql. Run through run.sh. Fake data only. Everything
-- happens in one transaction that is rolled back.
--
-- The calculation itself is tested by compare_points.mjs. This file tests who
-- may run it, the functions that load one student, and the academic years.

-- ---------------------------------------------------------------
-- Helpers (temporary, the first three are the same as in the 007 test)
-- ---------------------------------------------------------------
create function pg_temp.ok(condition boolean, label text) returns void
language plpgsql as $$
begin
  if condition is not true then
    raise exception 'FAILED: %', label;
  end if;
  raise notice 'ok - %', label;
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

-- The statement must fail with exactly this message.
create function pg_temp.fails(statement text, want text) returns void
language plpgsql as $$
declare
  got text := 'no error';
begin
  begin
    execute statement;
  exception when others then
    got := sqlerrm;
  end;
  if got <> want then
    raise exception 'FAILED: % (wanted "%", got "%")', statement, want, got;
  end if;
  raise notice 'ok - refused: %', want;
end $$;

-- Add a submission. Approved ones are added as pending and then approved, as
-- the table requires.
create function pg_temp.add(id uuid, student uuid, rule text, starts_at timestamptz, awarded numeric default null,
                            changes jsonb default '{}') returns void
language plpgsql as $$
declare
  part text[] := string_to_array(rule, '/');
  s public.submissions;
begin
  s := jsonb_populate_record(null::public.submissions, jsonb_build_object(
    'id', id, 'student_id', student, 'category_id', part[1], 'activity_id', part[2], 'criteria_id', part[3],
    'event_name', 'Fake event', 'event_starts_at', starts_at, 'status', 'pending', 'flags', '{}'::jsonb,
    'version', 1, 'created_at', now(), 'updated_at', now()) || changes);
  insert into public.submissions select s.*;
  if awarded is not null then
    update public.submissions t
      set status = 'approved', awarded_points = awarded, reviewed_at = now(),
          reviewer_id = '00000000-0000-0000-0000-000000000001'
      where t.id = s.id;
  end if;
end $$;

create function pg_temp.id(n integer) returns uuid
language sql as $$ select ('00000000-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid $$;

begin;

-- ---------------------------------------------------------------
-- Nobody using the app may execute anything
-- ---------------------------------------------------------------
do $$
declare
  f regprocedure;
  r text;
  expected regprocedure[] := array[
    'public.points_ceiling(integer, text, text, text, numeric)',
    'public.points_results(integer, public.submissions[])',
    'public.points_totals(integer, text, public.submissions[])',
    'public.points_with_pending(integer, public.submissions[])',
    'public.points_gain(integer, public.submissions[], uuid)',
    'public.student_rule_version(uuid)',
    'public.student_submissions(uuid)',
    'public.student_points_results(uuid)',
    'public.student_points_totals(uuid)',
    'public.submission_points_gain(uuid)'];
begin
  foreach f in array expected loop
    foreach r in array array['anon', 'authenticated', 'service_role'] loop
      perform pg_temp.ok(not has_function_privilege(r, f, 'EXECUTE'), r || ' cannot execute ' || f);
    end loop;
    perform pg_temp.ok(
      (select not p.prosecdef and p.provolatile = 's' and p.proconfig = array['search_path=""']
              and not exists (select 1 from aclexplode(p.proacl) a where a.grantee = 0)
       from pg_proc p where p.oid = f),
      f || ' is security invoker, stable, has an empty search_path and is not public');
  end loop;

  -- A function added to this group later must be added to the list above.
  perform pg_temp.ok(
    (select count(*) = cardinality(expected) from pg_proc p
     where p.pronamespace = 'public'::regnamespace and p.proname ~ '^(points|student|submission)_'),
    'no other points function exists');

  foreach r in array array['anon', 'authenticated', 'service_role'] loop
    perform pg_temp.denied(r, format('select public.student_points_totals(%L)', pg_temp.id(10)));
    perform pg_temp.denied(r, 'select * from public.points_results(1, ''{}'')');
  end loop;
end $$;

-- ---------------------------------------------------------------
-- Fake people, years and rules. Admission year 2025 has version 2: the
-- blood donation caps are 15 and the targets are 90 and 70.
-- ---------------------------------------------------------------
insert into public.people (id, email, full_name, admission_year, entry_type) values
  (pg_temp.id(1), 'proctor.one@example.com', 'Proctor One', null, null),
  (pg_temp.id(10), 'student.a@example.com', 'Student A', 2024, 'regular'),
  (pg_temp.id(11), 'student.b@example.com', 'Student B', 2025, 'lateral'),
  (pg_temp.id(12), 'student.c@example.com', 'Student C', null, null);

insert into public.academic_years (id, label, starts_on, ends_on) values
  (pg_temp.id(901), '2024-25', '2024-10-01', '2025-09-30'),
  (pg_temp.id(902), '2025-26', '2025-10-01', '2026-08-31');

do $$ begin
  perform pg_temp.copy_v1(2);
  update public.rule_sets set regular_target = 90, lateral_target = 70 where version = 2;
  update public.rule_criteria set points = 15 where rule_set_version = 2 and category_id = 'nss_clubs' and points > 15;
  update public.rule_activities set cap = 15 where rule_set_version = 2 and category_id = 'nss_clubs';
  update public.rule_categories set cap = 15 where rule_set_version = 2 and id = 'nss_clubs';
  update public.rule_sets set status = 'published', published_at = now() where version = 2;
  insert into public.rule_assignments (admission_year, rule_set_version) values (2025, 2);
end $$;

-- ---------------------------------------------------------------
-- One student, with events around the borders of the academic years.
-- India is 5:30 ahead of UTC, so 18:29:59 UTC is the last second of a day.
--   20  30 Sep 2024 23:59:59 in India: before every year        10 points
--   21   1 Oct 2024 00:00:00 in India: 2024-25                  20
--   22  30 Sep 2025 23:59:59.999999 in India: 2024-25           12
--   23   1 Oct 2025 00:00:00 in India: 2025-26, 12 + 10 > 20     8 of 10
--   24   1 Sep 2026 00:00:00 in India: after every year          3.8
--   25  pending, patent filed, 10
--   26  on hold, patent granted, 20
-- Counted 10 + 20 + 12 + 8 + 3.8 = 53.8, excess 2, remaining 46.2.
-- ---------------------------------------------------------------
do $$
declare
  a uuid := pg_temp.id(10);
  t jsonb;
begin
  perform pg_temp.add(pg_temp.id(20), a, 'fest_phaseshift/phaseshift_role/volunteer', '2024-09-30 18:29:59+00', 10);
  perform pg_temp.add(pg_temp.id(21), a, 'fest_utsav/utsav_role/core', '2024-09-30 18:30:00+00', 20);
  perform pg_temp.add(pg_temp.id(22), a, 'nss_clubs/blood_donation/more_than_once_year', '2025-09-30 18:29:59.999999+00', 12);
  perform pg_temp.add(pg_temp.id(23), a, 'nss_clubs/blood_donation/once_semester', '2025-09-30 18:30:00+00', 10);
  perform pg_temp.add(pg_temp.id(24), a, 'sponsorship/sponsorship/per_rupee', '2026-08-31 18:30:00+00', 3.8, '{"units":38000}');
  perform pg_temp.add(pg_temp.id(25), a, 'patents/patent/filed', '2025-02-01 10:00+05:30');
  perform pg_temp.add(pg_temp.id(26), a, 'patents/patent/granted', '2025-03-01 10:00+05:30', null, '{"status":"on_hold"}');

  t := public.student_points_totals(a);
  perform pg_temp.ok(t -> 'counted' = '53.8' and t -> 'excess' = '2' and t -> 'target' = '100' and t -> 'remaining' = '46.2',
    'the totals of student A');
  perform pg_temp.ok(t -> 'if_approved' = '63.8', 'if approved adds the pending 10, not the one on hold');
  perform pg_temp.ok(t -> 'rule_version' = '1', 'student A has the default rules');
  perform pg_temp.ok(
    t -> 'by_category' @> '{"fest_phaseshift": 10, "fest_utsav": 20, "nss_clubs": 20, "sponsorship": 3.8, "patents": 0}',
    'the totals per category');
  perform pg_temp.ok(
    (select count(*) = 18 from jsonb_object_keys(t -> 'by_category'))
    and (select count(*) = 21 from jsonb_object_keys(t -> 'by_activity')),
    'every category and activity is listed');
  perform pg_temp.ok(t -> 'by_activity' -> 'nss_clubs/blood_donation' = '20', 'the totals per activity');
  perform pg_temp.ok(t -> 'by_group' = '{"college": 0, "ngo": 0}', 'the totals per group');

  perform pg_temp.ok(t -> 'by_year' = jsonb_build_array(
      jsonb_build_object('academic_year_id', pg_temp.id(901), 'label', '2024-25', 'counted', 32),
      jsonb_build_object('academic_year_id', pg_temp.id(902), 'label', '2025-26', 'counted', 8)),
    'the academic year follows the start date in India, to the microsecond');
  perform pg_temp.ok(t -> 'outside_years' = jsonb_build_array(
      jsonb_build_object('submission_id', pg_temp.id(20), 'counted', 10),
      jsonb_build_object('submission_id', pg_temp.id(24), 'counted', 3.8)),
    'events outside every year are listed separately');

  perform pg_temp.ok(
    (select array_agg(r.submission_id) = array[pg_temp.id(20), pg_temp.id(21), pg_temp.id(22), pg_temp.id(23), pg_temp.id(24)]
            and array_agg(r.status) = array['counted', 'counted', 'counted', 'partial', 'counted']
            and array_agg(r.counted) = array[10, 20, 12, 8, 3.8]
     from public.student_points_results(a) r),
    'the results of student A, in event order');

  perform pg_temp.ok((select g.ceiling = 10 and g.gain = 10 and not g.capped from public.submission_points_gain(pg_temp.id(25)) g),
    'the gain of a pending submission');
  perform pg_temp.ok((select g.ceiling = 20 and g.gain = 20 and not g.capped from public.submission_points_gain(pg_temp.id(26)) g),
    'the gain of a submission on hold');
end $$;

-- ---------------------------------------------------------------
-- Another student with another rule version sees only their own rows.
-- 10 + 10 under a cap of 15: 15 counted, 5 excess, target 70 (lateral).
-- ---------------------------------------------------------------
do $$
declare
  b uuid := pg_temp.id(11);
  t jsonb;
begin
  perform pg_temp.add(pg_temp.id(30), b, 'nss_clubs/blood_donation/once_semester', '2025-11-01 10:00+05:30', 10);
  perform pg_temp.add(pg_temp.id(31), b, 'nss_clubs/blood_donation/once_semester', '2026-03-01 10:00+05:30', 10);
  perform pg_temp.add(pg_temp.id(32), b, 'nss_clubs/indec/once_year', '2026-04-01 10:00+05:30');
  t := public.student_points_totals(b);
  perform pg_temp.ok(t -> 'counted' = '15' and t -> 'excess' = '5' and t -> 'target' = '70' and t -> 'remaining' = '55'
    and t -> 'rule_version' = '2', 'student B is calculated with version 2 and the lateral target');
  perform pg_temp.ok((select g.ceiling = 15 and g.gain = 0 and g.capped from public.submission_points_gain(pg_temp.id(32)) g),
    'no gain in a full category, because of the cap');

  t := public.student_points_totals(pg_temp.id(12));
  perform pg_temp.ok(t -> 'counted' = '0' and t -> 'excess' = '0' and t -> 'target' = '100' and t -> 'remaining' = '100'
    and t -> 'if_approved' = '0' and t -> 'outside_years' = '[]', 'a person without submissions has zeros, not nulls');
end $$;

-- ---------------------------------------------------------------
-- Errors instead of a silent 0
-- ---------------------------------------------------------------
do $$ begin
  perform pg_temp.fails(format('select public.student_points_totals(%L)', pg_temp.id(99)),
    format('Person %s does not exist', pg_temp.id(99)));
  perform pg_temp.fails(format('select * from public.submission_points_gain(%L)', pg_temp.id(99)),
    format('Submission %s does not exist', pg_temp.id(99)));
  perform pg_temp.fails(format('select * from public.submission_points_gain(%L)', pg_temp.id(20)),
    format('Submission %s is already approved', pg_temp.id(20)));
  perform pg_temp.fails(format('select * from public.points_gain(1, ''{}'', %L)', pg_temp.id(20)),
    format('Submission %s is not in the list', pg_temp.id(20)));
  perform pg_temp.fails('select * from public.points_results(77, ''{}'')', 'Rule set 77 does not exist');
  perform pg_temp.fails('select * from public.points_results(null, ''{}'')', 'Rule set (none) does not exist');
end $$;

do $$ begin
  delete from public.rule_assignments where admission_year is null;
  perform pg_temp.fails(format('select public.student_points_totals(%L)', pg_temp.id(10)),
    'No rule set is assigned to admission year 2024');
  insert into public.rule_assignments (admission_year, rule_set_version) values (null, 1);
end $$;

-- ---------------------------------------------------------------
-- Time. The limits are loose on purpose: they catch a calculation that has
-- become many times slower, not a slow machine.
-- ---------------------------------------------------------------
insert into public.people (id, email, full_name, admission_year, entry_type)
select pg_temp.id(1000 + n), format('student.%s@example.com', n), 'Student ' || n, 2024, 'regular'
from generate_series(0, 40) n;

-- Student 0 has 200 submissions, students 1 to 40 have 30 each. The criteria
-- take turns, and every submission in an activity with stages replaces the
-- previous one there. Every fifth submission stays pending.
do $$
declare
  k record;
  criteria record;
  previous uuid;
  this uuid;
begin
  for k in
    select pg_temp.id(1000 + n) as student, i, n * 1000 + 100000 + i as number
    from generate_series(0, 40) n
    cross join lateral generate_series(1, case when n = 0 then 200 else 30 end) i
  loop
    select c.category_id, c.activity_id, c.id, c.min_units, a.stages into criteria
    from public.rule_criteria c
    join public.rule_activities a
      on (a.rule_set_version, a.category_id, a.id) = (c.rule_set_version, c.category_id, c.activity_id)
    where c.rule_set_version = 1
    order by c.category_id, c.activity_id, c.id offset k.i % 46 limit 1;

    this := pg_temp.id(k.number);
    previous := null;
    if criteria.stages then
      select s.id into previous from public.submissions s
      where s.student_id = k.student and (s.category_id, s.activity_id) = (criteria.category_id, criteria.activity_id)
      order by s.event_starts_at desc limit 1;
    end if;
    perform pg_temp.add(this, k.student, concat_ws('/', criteria.category_id, criteria.activity_id, criteria.id),
      '2025-01-01 10:00+05:30'::timestamptz + k.i * interval '1 day',
      case when k.i % 5 > 0 then 5 end,
      jsonb_build_object('units', criteria.min_units, 'supersedes_id', previous));
  end loop;
end $$;

do $$
declare
  started timestamptz;
  took numeric;
  pending uuid := (select s.id from public.submissions s
                   where s.student_id = pg_temp.id(1000) and s.status = 'pending' order by s.id limit 1);
begin
  perform pg_temp.ok((select count(*) = 200 from public.submissions s where s.student_id = pg_temp.id(1000)),
    'one student has 200 submissions');

  started := clock_timestamp();
  perform public.student_points_totals(pg_temp.id(1000));
  took := round(extract(epoch from clock_timestamp() - started) * 1000, 1);
  raise notice 'time - totals of one student with 200 submissions: % ms', took;
  perform pg_temp.ok(took < 2000, 'under 2 seconds');

  started := clock_timestamp();
  perform * from public.submission_points_gain(pending);
  took := round(extract(epoch from clock_timestamp() - started) * 1000, 1);
  raise notice 'time - gain of one submission of that student: % ms', took;
  perform pg_temp.ok(took < 2000, 'under 2 seconds');

  started := clock_timestamp();
  perform public.student_points_totals(p.id) from public.people p
    where p.id between pg_temp.id(1001) and pg_temp.id(1040);
  took := round(extract(epoch from clock_timestamp() - started) * 1000, 1);
  raise notice 'time - totals of 40 students with 30 submissions each: % ms', took;
  perform pg_temp.ok(took < 10000, 'under 10 seconds');
end $$;

rollback;
