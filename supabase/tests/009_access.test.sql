-- Tests for 009_access.sql. Run through run.sh. Fake data only. Everything
-- happens in one transaction that is rolled back.
--
-- Signs in as every kind of person and checks every table and the points
-- function: what they see and what they must not see. The expected rows are
-- worked out by hand from the table at the top of 009_access.sql. Stored files
-- are in 010_storage.test.sql.

-- ---------------------------------------------------------------
-- Helpers (temporary)
-- ---------------------------------------------------------------
create function pg_temp.ok(condition boolean, label text) returns void
language plpgsql as $$
begin
  if condition is not true then
    raise exception 'FAILED: %', label;
  end if;
  raise notice 'ok - %', label;
end $$;

create function pg_temp.id(n integer) returns uuid
language sql as $$ select ('00000000-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid $$;

-- Run a query that gives one text column, as person n. 0 is a signed-in user
-- without an email. The rows come back sorted.
create function pg_temp.seen(n integer, query text) returns text[]
language plpgsql as $$
declare
  result text[];
begin
  perform set_config('request.jwt.claims',
    case when n = 0 then '{}' else format('{"email":"person.%s@example.com"}', n) end, true);
  perform set_config('role', 'authenticated', true);
  execute format('select coalesce(array_agg(x order by x collate "C"), ''{}'') from (%s) q(x)', query) into result;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  return result;
end $$;

-- The error of a statement, as person n or as a role (n is null).
create function pg_temp.error_of(n integer, as_role text, statement text) returns text
language plpgsql as $$
declare
  got text := 'no error';
  state text;
  message text;
  detail text;
  hint text;
begin
  begin
    perform set_config('request.jwt.claims',
      case when coalesce(n, 0) = 0 then '{}' else format('{"email":"person.%s@example.com"}', n) end, true);
    perform set_config('role', as_role, true);
    execute statement;
  exception when others then
    get stacked diagnostics state = returned_sqlstate, message = message_text,
      detail = pg_exception_detail, hint = pg_exception_hint;
    got := trim(concat_ws(' ', state, message, detail, hint));
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  return got;
end $$;

-- How each table is shown in the lists below: by the last digits of the id,
-- or for the rules by version and number of rows.
create temp table shown (tbl text primary key, query text);
insert into shown
select t, format('select right(id::text, 12)::int::text from public.%I', t)
from unnest(array['people', 'proctor_assignments', 'academic_years', 'submissions', 'submission_files',
                  'year_locks', 'year_lock_exceptions']) t;
insert into shown
select t, format('select rule_set_version || '':'' || count(*) from public.%I group by rule_set_version', t)
from unnest(array['rule_groups', 'rule_categories', 'rule_activities', 'rule_criteria', 'rule_assignments']) t;
insert into shown values
  ('user_roles', 'select right(person_id::text, 12)::int || '' '' || role from public.user_roles'),
  ('rule_sets', 'select version::text from public.rule_sets'),
  ('rejection_reasons', 'select code from public.rejection_reasons'),
  ('settings', 'select key from public.settings'),
  ('audit_log', 'select distinct table_name from public.audit_log');

begin;

-- ---------------------------------------------------------------
-- The functions
-- ---------------------------------------------------------------
do $$
declare
  f regprocedure;
  r text;
begin
  foreach f in array array['public.has_role(text)', 'public.is_registered()', 'public.my_student_ids()',
                           'public.my_proctor_id()', 'public.get_student_points(uuid)']::regprocedure[] loop
    perform pg_temp.ok(
      (select p.prosecdef and p.provolatile = 's' and p.proconfig = array['search_path=""']
              and not exists (select 1 from aclexplode(p.proacl) a where a.grantee = 0)
       from pg_proc p where p.oid = f),
      f || ' is security definer, stable, has an empty search_path and is not public');
    perform pg_temp.ok(has_function_privilege('authenticated', f, 'EXECUTE'), 'authenticated can execute ' || f);
    foreach r in array array['anon', 'service_role'] loop
      perform pg_temp.ok(not has_function_privilege(r, f, 'EXECUTE'), r || ' cannot execute ' || f);
    end loop;
  end loop;

  perform pg_temp.ok(
    not exists (select 1 from pg_policies p
                where p.schemaname = 'public' and p.tablename <> 'entries'
                  and concat(p.qual, p.with_check) ~* '\m(auth\.|email)'),
    'no v2 policy uses auth.* or an email address');
end $$;

-- ---------------------------------------------------------------
-- Fake people. The email of person n is person.n@example.com.
--   1  proctor of A and of D             10  student A
--   2  proctor of B                      11  student B
--   3  former proctor of A               12  student who is also an admin
--   4  proctor without students          13  student D, deactivated
--   5  no role                           14  student C
--   6  admin                             90  signed in, not in people
--   8  proctor of C who is also an admin  0  no email at all
-- ---------------------------------------------------------------
insert into public.people (id, email, full_name, admission_year, active)
select pg_temp.id(n), format('person.%s@example.com', n), 'Person ' || n,
       case when n >= 10 then 2024 end, n <> 13
from unnest(array[1, 2, 3, 4, 5, 6, 8, 10, 11, 12, 13, 14]) n;

insert into public.user_roles (person_id, role)
select pg_temp.id(n), role
from (values (1, 'proctor'), (2, 'proctor'), (3, 'proctor'), (4, 'proctor'), (6, 'admin'),
             (8, 'proctor'), (8, 'admin'), (10, 'student'), (11, 'student'),
             (12, 'student'), (12, 'admin'), (13, 'student'), (14, 'student')) v(n, role);

insert into public.proctor_assignments (id, student_id, proctor_id, starts_at, ends_at) values
  (pg_temp.id(51), pg_temp.id(10), pg_temp.id(3), '2025-01-01', '2025-02-01'),
  (pg_temp.id(52), pg_temp.id(10), pg_temp.id(1), '2025-02-01', null),
  (pg_temp.id(53), pg_temp.id(11), pg_temp.id(2), '2025-01-01', null),
  (pg_temp.id(54), pg_temp.id(13), pg_temp.id(1), '2025-01-01', null),
  (pg_temp.id(55), pg_temp.id(14), pg_temp.id(8), '2025-01-01', null);

insert into public.academic_years (id, label, starts_on, ends_on) values
  (pg_temp.id(61), '2024-25', '2024-10-01', '2025-09-30'),
  (pg_temp.id(62), '2025-26', '2025-10-01', '2026-08-31');

-- Version 2 is a draft with one group and one category.
insert into public.rule_sets (version, label) values (2, 'Draft');
insert into public.rule_groups (rule_set_version, id, label, cap, display_order) values (2, 'college', 'College', 60, 1);
insert into public.rule_categories (rule_set_version, id, label, cap, display_order) values (2, 'patents', 'Patents', 20, 1);
insert into public.rule_activities (rule_set_version, category_id, id, label, cap, display_order) values (2, 'patents', 'patent', 'Patent', 20, 1);
insert into public.rule_criteria (rule_set_version, category_id, activity_id, id, label, point_type, points, display_order)
  values (2, 'patents', 'patent', 'filed', 'Filing', 'fixed', 10, 1);

-- 101 and 102 by A, 103 by B, 104 by D, 105 by the student who is an admin,
-- 106 by C. 101 is approved below.
insert into public.submissions (id, student_id, category_id, activity_id, criteria_id, event_name, event_starts_at)
select pg_temp.id(s), pg_temp.id(student), split_part(rule, '/', 1), split_part(rule, '/', 2), split_part(rule, '/', 3),
       'Event ' || s, '2025-01-10 10:00+05:30'
from (values (101, 10, 'nss_clubs/blood_donation/once_semester'),
             (102, 10, 'patents/patent/filed'),
             (103, 11, 'nss_clubs/blood_donation/once_semester'),
             (104, 13, 'nss_clubs/blood_donation/once_semester'),
             (105, 12, 'nss_clubs/blood_donation/once_semester'),
             (106, 14, 'nss_clubs/blood_donation/once_semester')) v(s, student, rule);

-- File 200 + n belongs to submission 100 + n. File 207 replaces 202.
insert into public.submission_files (id, submission_id, kind, storage_path, original_name, mime_type, size_bytes)
select pg_temp.id(100 + s), pg_temp.id(s), 'certificate',
       concat_ws('/', (select student_id from public.submissions where id = pg_temp.id(s)), pg_temp.id(s), pg_temp.id(100 + s)),
       'c.pdf', 'application/pdf', 1000
from generate_series(101, 106) s;
update public.submission_files set replaced_at = now() where id = pg_temp.id(202);
insert into public.submission_files (id, submission_id, kind, storage_path, original_name, mime_type, size_bytes) values
  (pg_temp.id(207), pg_temp.id(102), 'certificate',
   concat_ws('/', pg_temp.id(10), pg_temp.id(102), pg_temp.id(207)), 'c.pdf', 'application/pdf', 1000);

update public.submissions
  set status = 'approved', awarded_points = 10, reviewer_id = pg_temp.id(1), reviewed_at = now()
  where id = pg_temp.id(101);

insert into public.year_locks (id, academic_year_id, admission_year, locked_by) values
  (pg_temp.id(71), pg_temp.id(62), 2024, pg_temp.id(6));
insert into public.year_lock_exceptions (id, year_lock_id, student_id, reason, opened_by) values
  (pg_temp.id(81), pg_temp.id(71), pg_temp.id(10), 'Fake reason', pg_temp.id(6));

-- ---------------------------------------------------------------
-- What each person sees. A person and table that is not listed: nothing.
-- ---------------------------------------------------------------
create temp table people_tested (n integer primary key, who text);
insert into people_tested values
  (1, 'proctor 1'), (2, 'proctor 2'), (3, 'the former proctor of A'), (4, 'a proctor without students'),
  (5, 'a person without a role'), (6, 'the admin'), (8, 'the proctor who is an admin'), (10, 'student A'),
  (11, 'student B'), (12, 'the student who is an admin'), (13, 'the deactivated student'),
  (14, 'student C'), (90, 'an unregistered user'), (0, 'a user without an email');

create temp table expected (n integer, tbl text, want text[], primary key (n, tbl));

-- Everybody registered: years, reasons and the published rules.
insert into expected
select n, tbl, want
from unnest(array[1, 2, 3, 4, 10, 11, 14]) n,
     (values ('academic_years', array['61', '62']),
             ('rejection_reasons', array['date_mismatch', 'name_mismatch', 'other', 'unreadable', 'wrong_certificate']),
             ('rule_sets', array['1']),
             ('rule_groups', array['1:2']),
             ('rule_categories', array['1:18']),
             ('rule_activities', array['1:21']),
             ('rule_criteria', array['1:46']),
             ('rule_assignments', array['1:1'])) v(tbl, want);

-- Admins: everything except files, and the draft rules as well.
insert into expected
select n, tbl, want
from unnest(array[6, 8, 12]) n,
     (values ('people', array['1', '10', '11', '12', '13', '14', '2', '3', '4', '5', '6', '8']),
             ('user_roles', array['1 proctor', '10 student', '11 student', '12 admin', '12 student', '13 student',
                                  '14 student', '2 proctor', '3 proctor', '4 proctor', '6 admin', '8 admin', '8 proctor']),
             ('proctor_assignments', array['51', '52', '53', '54', '55']),
             ('academic_years', array['61', '62']),
             ('rejection_reasons', array['date_mismatch', 'name_mismatch', 'other', 'unreadable', 'wrong_certificate']),
             ('rule_sets', array['1', '2']),
             ('rule_groups', array['1:2', '2:1']),
             ('rule_categories', array['1:18', '2:1']),
             ('rule_activities', array['1:21', '2:1']),
             ('rule_criteria', array['1:46', '2:1']),
             ('rule_assignments', array['1:1']),
             ('submissions', array['101', '102', '103', '104', '105', '106']),
             ('audit_log', array['submissions', 'year_lock_exceptions', 'year_locks']),
             ('settings', array['proctor_digest_oldest_days', 'proctor_digest_pending_count']),
             ('year_locks', array['71']),
             ('year_lock_exceptions', array['81'])) v(tbl, want);

insert into expected values
  -- D is deactivated and still a current student of proctor 1.
  (1, 'people', array['1', '10', '13']),
  (1, 'user_roles', array['1 proctor']),
  (1, 'proctor_assignments', array['52', '54']),
  (1, 'submissions', array['101', '102', '104']),
  (1, 'submission_files', array['201', '202', '204', '207']),

  (2, 'people', array['11', '2']),
  (2, 'user_roles', array['2 proctor']),
  (2, 'proctor_assignments', array['53']),
  (2, 'submissions', array['103']),
  (2, 'submission_files', array['203']),

  (3, 'people', array['3']),
  (3, 'user_roles', array['3 proctor']),
  (4, 'people', array['4']),
  (4, 'user_roles', array['4 proctor']),

  (10, 'people', array['1', '10']),
  (10, 'user_roles', array['10 student']),
  (10, 'proctor_assignments', array['51', '52']),
  (10, 'submissions', array['101', '102']),
  (10, 'submission_files', array['201', '202', '207']),

  (11, 'people', array['11', '2']),
  (11, 'user_roles', array['11 student']),
  (11, 'proctor_assignments', array['53']),
  (11, 'submissions', array['103']),
  (11, 'submission_files', array['203']),

  (14, 'people', array['14', '8']),
  (14, 'user_roles', array['14 student']),
  (14, 'proctor_assignments', array['55']),
  (14, 'submissions', array['106']),
  (14, 'submission_files', array['206']),

  -- Both roles: all submissions as an admin, but only these files.
  (8, 'submission_files', array['206']),
  (12, 'submission_files', array['205']);

create function pg_temp.check_tables(only_n integer default null) returns void
language plpgsql as $$
declare
  c record;
  got text[];
begin
  for c in
    select p.n, p.who, s.tbl, s.query, coalesce(e.want, '{}') as want
    from people_tested p cross join shown s
    left join expected e on (e.n, e.tbl) = (p.n, s.tbl)
    where p.n = coalesce(only_n, p.n)
    order by p.n, s.tbl
  loop
    got := pg_temp.seen(c.n, c.query);
    if got <> c.want then
      raise exception 'FAILED: % in %: wanted %, got %', c.who, c.tbl, c.want, got;
    end if;
    raise notice 'ok - % sees in %: %', c.who, c.tbl, case when got = '{}' then 'nothing' else got::text end;
  end loop;
end $$;

do $$ begin
  perform pg_temp.ok(
    (select array_agg(c.relname::text order by c.relname::text collate "C") from pg_class c
     where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm', 'f') and c.relname <> 'entries')
    = (select array_agg(tbl order by tbl collate "C") from shown),
    'every v2 table is checked');
  perform pg_temp.check_tables();
end $$;

-- ---------------------------------------------------------------
-- Not signed in
-- ---------------------------------------------------------------
do $$
declare
  t text;
begin
  for t in select tbl from shown order by tbl loop
    perform pg_temp.ok(pg_temp.error_of(null, 'anon', 'select 1 from public.' || t) like '42501 %', 'anon cannot read ' || t);
  end loop;
end $$;

-- ---------------------------------------------------------------
-- An admin finds no storage path and no file id anywhere, except (for a person
-- with a second role) in the files of that role.
-- ---------------------------------------------------------------
do $$
declare
  f record;
  t text;
  n integer;
  hits text[];
  own boolean;
begin
  perform pg_temp.ok(
    (select count(*) = 7 from public.submission_files)
    and (select count(distinct sf.id) = 7 from public.submission_files sf
         join public.audit_log l on l.new_row ->> 'storage_path' = sf.storage_path),
    'the 7 storage paths are in the log, so there is something to hide');

  foreach n in array array[6, 8, 12] loop
    for f in select id, storage_path from public.submission_files order by id loop
      own := (n = 8 and f.id = pg_temp.id(206)) or (n = 12 and f.id = pg_temp.id(205));
      for t in select tbl from shown order by tbl loop
        hits := pg_temp.seen(n, format('select ''hit'' from public.%I x where x::text like %L or x::text like %L',
          t, '%' || f.storage_path || '%', '%' || f.id || '%'));
        if (cardinality(hits) > 0) <> (own and t = 'submission_files') then
          raise exception 'FAILED: person % finds file % in % % times', n, f.id, t, cardinality(hits);
        end if;
      end loop;
    end loop;
    raise notice 'ok - person % finds no storage path or file id, except in the files of a second role', n;
  end loop;

  perform pg_temp.ok(
    pg_temp.seen(6, 'select count(*)::text from public.audit_log')
      = (select array[count(*)::text] from public.audit_log where table_name <> 'submission_files'),
    'the admin sees every other row of the log');
end $$;

-- ---------------------------------------------------------------
-- Points. A has 10 approved (101) and 10 pending (102): 10 counted, 20 if
-- approved, 90 remaining of 100. B has 10 pending: 0 counted, 10 if approved.
-- ---------------------------------------------------------------
create temp table points_allowed (n integer primary key, students integer[]);
insert into points_allowed values
  (1, array[10, 13]), (2, array[11]), (3, '{}'), (4, '{}'), (5, '{}'),
  (6, array[10, 11, 12, 13, 14]), (8, array[10, 11, 12, 13, 14]), (12, array[10, 11, 12, 13, 14]),
  (10, array[10]), (11, array[11]), (13, '{}'), (14, array[14]), (90, '{}'), (0, '{}');

create function pg_temp.check_points() returns void
language plpgsql as $$
declare
  c record;
  target integer;
  got text;
  want text;
begin
  for c in select a.n, a.students, p.who from points_allowed a join people_tested p using (n) order by a.n loop
    -- 1 is a proctor, 5 has no role, 99 does not exist, null is no student.
    foreach target in array array[10, 11, 12, 13, 14, 1, 5, 99, null] loop
      got := pg_temp.error_of(c.n, 'authenticated', format('select public.get_student_points(%L)', pg_temp.id(target)));
      want := case when target = any (c.students) then 'no error' else 'P0002 Student not found' end;
      if got <> want then
        raise exception 'FAILED: % asks for the points of %: %', c.who, target, got;
      end if;
    end loop;
    raise notice 'ok - % gets the points of % and the same refusal for everybody else', c.who, c.students;
  end loop;
end $$;

do $$
declare
  n integer;
  a jsonb;
begin
  perform pg_temp.ok((select count(*) = 14 from points_allowed join people_tested using (n)), 'everybody is checked for points');
  perform pg_temp.check_points();
  perform pg_temp.ok(
    pg_temp.error_of(null, 'anon', format('select public.get_student_points(%L)', pg_temp.id(10))) like '42501 %',
    'anon cannot ask for points');

  foreach n in array array[10, 1, 6] loop
    a := (pg_temp.seen(n, format('select public.get_student_points(%L)::text', pg_temp.id(10))))[1]::jsonb;
    perform pg_temp.ok(
      a -> 'results' = jsonb_build_array(jsonb_build_object(
        'submission_id', pg_temp.id(101), 'raw', 10, 'counted', 10, 'excess', 0, 'status', 'counted', 'reasons', '[]'::jsonb))
      and a -> 'totals' @> '{"counted": 10, "excess": 0, "target": 100, "remaining": 90, "if_approved": 20, "rule_version": 1}'
      and (select array_agg(k order by k) = array['results', 'totals'] from jsonb_object_keys(a) k),
      format('person %s gets the right points of student A', n));
  end loop;

  a := (pg_temp.seen(11, format('select public.get_student_points(%L)::text', pg_temp.id(11))))[1]::jsonb;
  perform pg_temp.ok(a -> 'results' = '[]' and a -> 'totals' @> '{"counted": 0, "if_approved": 10, "remaining": 100}',
    'student B gets the right points');
end $$;

-- ---------------------------------------------------------------
-- Nobody can write directly
-- ---------------------------------------------------------------
do $$
declare
  p record;
  t record;
  statement text;
  got text;
  tried integer;
begin
  for p in
    select n, who, 'authenticated' as as_role from people_tested
    union all select null, 'anon', 'anon'
    order by n
  loop
    tried := 0;
    for t in
      select s.tbl, (select quote_ident(a.attname) from pg_attribute a
                     where a.attrelid = ('public.' || s.tbl)::regclass and a.attnum > 0 and not a.attisdropped
                     order by a.attnum desc limit 1) as col
      from shown s order by s.tbl
    loop
      foreach statement in array array[
        format('insert into public.%I default values', t.tbl),
        format('update public.%I set %s = %s', t.tbl, t.col, t.col),
        format('delete from public.%I', t.tbl),
        format('truncate public.%I cascade', t.tbl)
      ] loop
        got := pg_temp.error_of(p.n, p.as_role, statement);
        if got not like '42501 permission denied for table %' then
          raise exception 'FAILED: % must not: % (got %)', p.who, statement, got;
        end if;
        tried := tried + 1;
      end loop;
    end loop;
    perform pg_temp.ok(tried = 17 * 4, format('%s: insert, update, delete and truncate are refused on all 17 tables', p.who));
  end loop;
end $$;

-- ---------------------------------------------------------------
-- Assigned to A, but without the proctor role
-- ---------------------------------------------------------------
savepoint unchanged;
update public.proctor_assignments set ends_at = now() where id = pg_temp.id(52);
insert into public.proctor_assignments (id, student_id, proctor_id) values (pg_temp.id(56), pg_temp.id(10), pg_temp.id(5));
update points_allowed set students = array[13] where n = 1;
-- A sees no proctor: person 5 does not count as one.
update expected set want = array['10'] where (n, tbl) = (10, 'people');
update expected set want = array['51', '52', '56'] where (n, tbl) = (10, 'proctor_assignments');
do $$ begin
  perform pg_temp.ok(true, 'person 5 is now assigned to A, without any role');
  perform pg_temp.check_tables(5);
  perform pg_temp.check_tables(10);
  perform pg_temp.check_points();
end $$;

-- With another role the same person is registered, but still not a proctor.
insert into public.user_roles (person_id, role) values (pg_temp.id(5), 'student');
insert into expected
  select 5, e.tbl, e.want from expected e
  where e.n = 4 and e.tbl not in ('people', 'user_roles');
insert into expected values (5, 'people', array['5']), (5, 'user_roles', array['5 student']);
do $$ begin
  perform pg_temp.ok(true, 'person 5 is now assigned to A, with the student role');
  perform pg_temp.check_tables(5);
  perform pg_temp.ok(
    pg_temp.error_of(5, 'authenticated', format('select public.get_student_points(%L)', pg_temp.id(10)))
      = 'P0002 Student not found', 'and does not get the points of A');
end $$;
rollback to unchanged;

-- ---------------------------------------------------------------
-- A proctor who loses the role, or is deactivated, sees nothing at once
-- ---------------------------------------------------------------
delete from public.user_roles where person_id = pg_temp.id(1);
delete from expected where n = 1;
update points_allowed set students = '{}' where n = 1;
update expected set want = array['10'] where (n, tbl) = (10, 'people');
do $$ begin
  perform pg_temp.ok(true, 'proctor 1 has now lost the role');
  perform pg_temp.check_tables(1);
  perform pg_temp.check_tables(10);
  perform pg_temp.check_points();
end $$;
rollback to unchanged;

update public.people set active = false where id in (pg_temp.id(1), pg_temp.id(6));
delete from expected where n in (1, 6);
update points_allowed set students = '{}' where n in (1, 6);
update expected set want = array['10'] where (n, tbl) = (10, 'people');
do $$ begin
  perform pg_temp.ok(true, 'proctor 1 and the admin are now deactivated');
  perform pg_temp.check_tables(1);
  perform pg_temp.check_tables(6);
  perform pg_temp.check_tables(10);
  perform pg_temp.check_points();
end $$;
rollback to unchanged;

-- ---------------------------------------------------------------
-- Reassigning A from proctor 1 to proctor 2: everybody is checked again
-- ---------------------------------------------------------------
update public.proctor_assignments set ends_at = now() where id = pg_temp.id(52);
insert into public.proctor_assignments (id, student_id, proctor_id) values (pg_temp.id(56), pg_temp.id(10), pg_temp.id(2));

update expected e set want = v.want
from (values
  (1, 'people', array['1', '13']),
  (1, 'proctor_assignments', array['54']),
  (1, 'submissions', array['104']),
  (1, 'submission_files', array['204']),
  (2, 'people', array['10', '11', '2']),
  (2, 'proctor_assignments', array['53', '56']),
  (2, 'submissions', array['101', '102', '103']),
  (2, 'submission_files', array['201', '202', '203', '207']),
  (10, 'people', array['10', '2']),
  (10, 'proctor_assignments', array['51', '52', '56']),
  (6, 'proctor_assignments', array['51', '52', '53', '54', '55', '56']),
  (8, 'proctor_assignments', array['51', '52', '53', '54', '55', '56']),
  (12, 'proctor_assignments', array['51', '52', '53', '54', '55', '56'])) v(n, tbl, want)
where (e.n, e.tbl) = (v.n, v.tbl);
update points_allowed set students = array[13] where n = 1;
update points_allowed set students = array[10, 11] where n = 2;
do $$ begin
  perform pg_temp.ok(true, 'A now belongs to proctor 2');
  perform pg_temp.check_tables();
  perform pg_temp.check_points();
end $$;
rollback to unchanged;

-- ---------------------------------------------------------------
-- Speed: 2,000 students with 10 submissions each (6 approved, 4 pending) and
-- one file per submission, 50 proctors with 40 students each. The triggers and
-- foreign keys are off while the rows are added.
-- ---------------------------------------------------------------
set local session_replication_role = replica;
insert into public.people (id, email, full_name, admission_year)
  select pg_temp.id(n), format('person.%s@example.com', n), 'Person ' || n, case when n >= 10000 then 2024 end
  from (select generate_series(3001, 3050) union all select generate_series(10001, 12000)) v(n);
insert into public.user_roles (person_id, role)
  select pg_temp.id(n), case when n >= 10000 then 'student' else 'proctor' end
  from (select generate_series(3001, 3050) union all select generate_series(10001, 12000)) v(n);
insert into public.proctor_assignments (student_id, proctor_id)
  select pg_temp.id(10001 + i), pg_temp.id(3001 + i % 50) from generate_series(0, 1999) i;
insert into public.submissions (id, student_id, category_id, activity_id, criteria_id, event_name, event_starts_at,
                                status, awarded_points, reviewer_id, reviewed_at)
  select pg_temp.id(100000 + i), pg_temp.id(10001 + i % 2000), 'nss_clubs', 'blood_donation', 'once_semester',
         'Event ' || i, '2025-01-01 10:00+05:30'::timestamptz + i * interval '1 minute',
         case when i < 12000 then 'approved' else 'pending' end,
         case when i < 12000 then 10 end, case when i < 12000 then pg_temp.id(1) end, case when i < 12000 then now() end
  from generate_series(0, 19999) i;
insert into public.submission_files (id, submission_id, kind, storage_path, original_name, mime_type, size_bytes)
  select pg_temp.id(200000 + i), pg_temp.id(100000 + i), 'certificate',
         concat_ws('/', pg_temp.id(10001 + i % 2000), pg_temp.id(100000 + i), pg_temp.id(200000 + i)), 'c.pdf', 'application/pdf', 1000
  from generate_series(0, 19999) i;
set local session_replication_role = origin;
analyze public.people, public.user_roles, public.proctor_assignments, public.submissions, public.submission_files;

-- Counts the calls of the functions used in the policies.
set local track_functions = 'all';

create function pg_temp.policy_calls() returns bigint
language sql volatile as $$
  select coalesce(sum(calls), 0)::bigint from pg_stat_xact_user_functions
  where funcname in ('has_role', 'is_registered', 'my_student_ids', 'my_proctor_id', 'current_person_id');
$$;

create function pg_temp.timed(n integer, query text, want_rows integer, label text) returns void
language plpgsql as $$
declare
  started timestamptz;
  took numeric;
  calls bigint := pg_temp.policy_calls();
  got integer;
begin
  started := clock_timestamp();
  got := cardinality(pg_temp.seen(n, query));
  took := round(extract(epoch from clock_timestamp() - started) * 1000, 1);
  calls := pg_temp.policy_calls() - calls;
  raise notice 'time - %: % ms, % rows, % calls of policy functions', label, took, got, calls;
  perform pg_temp.ok(got = want_rows, format('%s: %s rows', label, want_rows));
  perform pg_temp.ok(took < 2000, 'under 2 seconds');
  -- Once per row would be hundreds or thousands.
  perform pg_temp.ok(calls between 1 and 40, 'the policy functions run once per query, not once per row');
end $$;

do $$
declare
  started timestamptz;
  took numeric;
begin
  perform pg_temp.timed(3001, 'select to_jsonb(s)::text from public.submissions s', 400, 'proctor, all submissions of 40 students');
  perform pg_temp.timed(3001, 'select to_jsonb(s)::text from public.submissions s where status = ''pending''', 160, 'proctor, the pending ones');
  perform pg_temp.timed(3001, 'select storage_path from public.submission_files', 400, 'proctor, all files');
  perform pg_temp.timed(3001, 'select full_name from public.people', 41, 'proctor, people');
  perform pg_temp.timed(10001, 'select to_jsonb(s)::text from public.submissions s', 10, 'student, own submissions');
  perform pg_temp.timed(6, 'select to_jsonb(s)::text from public.submissions s', 20006, 'admin, every submission');

  started := clock_timestamp();
  perform pg_temp.seen(3001, 'select public.get_student_points(x)::text from unnest(public.my_student_ids()) x');
  took := round(extract(epoch from clock_timestamp() - started) * 1000, 1);
  raise notice 'time - proctor, points of 40 students: % ms', took;
  perform pg_temp.ok(took < 10000, 'under 10 seconds');
end $$;

rollback;
