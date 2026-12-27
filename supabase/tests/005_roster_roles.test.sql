-- Tests for 005_roster_roles.sql. Run through run.sh. Fake data only.
-- Everything happens in one transaction that is rolled back at the end.

begin;

-- ---------------------------------------------------------------
-- Helpers (temporary, vanish with the session)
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

-- current_person_id() as a signed-in user with these token claims.
create function pg_temp.person_for(claims text) returns uuid
language plpgsql as $$
declare
  result uuid;
begin
  perform set_config('request.jwt.claims', claims, true);
  perform set_config('role', 'authenticated', true);
  result := public.current_person_id();
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  return result;
end $$;

-- ---------------------------------------------------------------
-- RLS and privileges
-- ---------------------------------------------------------------
do $$
declare
  t record;
  r text;
  f text;
  n int := 0;
  seen bigint;
begin
  for t in
    select c.relname, c.relrowsecurity
    from pg_class c
    where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
    order by c.relname
  loop
    n := n + 1;
    perform pg_temp.ok(t.relrowsecurity, 'RLS enabled on ' || t.relname);
  end loop;
  perform pg_temp.ok(n >= 5, 'the RLS check saw all the tables');

  foreach r in array array['anon'] loop
    foreach f in array array['academic_years', 'people', 'user_roles', 'proctor_assignments'] loop
      -- A comma list means "any of these".
      perform pg_temp.ok(
        not has_table_privilege(r, 'public.' || f,
          'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
        and not has_any_column_privilege(r, 'public.' || f, 'SELECT, INSERT, UPDATE, REFERENCES'),
        r || ' has no privilege on ' || f);
      perform pg_temp.denied(r, 'select * from public.' || f);
    end loop;
  end loop;

  foreach f in array array['academic_years', 'people', 'user_roles', 'proctor_assignments'] loop
    -- Since 009 a signed-in user may read, within the policies, and nothing else.
    perform pg_temp.ok(has_table_privilege('authenticated', 'public.' || f, 'SELECT'), 'authenticated may read ' || f);
    perform pg_temp.ok(
      not has_table_privilege('authenticated', 'public.' || f,
        'INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN')
      and not has_any_column_privilege('authenticated', 'public.' || f, 'INSERT, UPDATE, REFERENCES'),
      'authenticated has no other privilege on ' || f);
    perform set_config('role', 'authenticated', true);
    execute 'select count(*) from public.' || f into seen;
    perform set_config('role', 'none', true);
    perform pg_temp.ok(seen = 0, 'without a sign-in there are 0 rows in ' || f);
  end loop;

  foreach f in array array['current_user_id()', 'current_user_email()', 'current_person_id()'] loop
    perform pg_temp.denied('anon', 'select public.' || f);
    perform pg_temp.ok(has_function_privilege('authenticated', 'public.' || f, 'EXECUTE'),
      'authenticated can execute ' || f);
  end loop;

  perform pg_temp.ok(
    (select p.prosecdef and p.proconfig = array['search_path=""']
     from pg_proc p where p.oid = 'public.current_person_id()'::regprocedure),
    'current_person_id is SECURITY DEFINER with an empty search_path');

  -- is_college_user() is from v1.
  perform pg_temp.ok(
    not exists (
      select 1 from pg_proc p
      where p.pronamespace = 'public'::regnamespace
        and p.prosrc ~* '\mauth\s*\.'
        and p.proname not in ('is_college_user', 'current_user_id', 'current_user_email')),
    'no other function calls auth.*');
end $$;

-- ---------------------------------------------------------------
-- Valid data is accepted
-- ---------------------------------------------------------------
insert into public.people (id, email, usn, full_name, branch, cluster, section, admission_year, entry_type) values
  ('00000000-0000-0000-0000-00000000000a', 'student.a@example.com', '1XX24CS001', 'Student A', 'CS', 'A', 'A', 2024, 'regular'),
  ('00000000-0000-0000-0000-00000000000b', 'student.b@example.com', '1XX24CS002', 'Student B', 'CS', null, 'A', 2024, 'lateral');
insert into public.people (id, email, full_name) values
  ('00000000-0000-0000-0000-000000000001', 'proctor.one@example.com', 'Proctor One'),
  ('00000000-0000-0000-0000-000000000002', 'proctor.two@example.com', 'Proctor Two');
insert into public.people (id, email, full_name, active) values
  ('00000000-0000-0000-0000-00000000000c', 'left@example.com', 'Person Who Left', false);

insert into public.user_roles (person_id, role) values
  ('00000000-0000-0000-0000-00000000000a', 'student'),
  ('00000000-0000-0000-0000-000000000001', 'proctor'),
  ('00000000-0000-0000-0000-000000000001', 'admin');

insert into public.academic_years (label, starts_on, ends_on, sem1_starts_on, sem1_ends_on, sem2_starts_on, sem2_ends_on) values
  ('2024-25', '2024-10-01', '2025-09-30', '2024-10-01', '2025-02-15', '2025-03-01', '2025-09-30');
insert into public.academic_years (label, starts_on, ends_on) values
  ('2025-26', '2025-10-01', '2026-08-31');

insert into public.proctor_assignments (student_id, proctor_id, starts_at) values
  ('00000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-000000000001', '2025-01-01');

do $$ begin
  perform pg_temp.ok((select bool_and(active) from public.people where email <> 'left@example.com'), 'active defaults to true');
  perform pg_temp.ok((select count(*) = 2 from public.user_roles where person_id = '00000000-0000-0000-0000-000000000001'), 'one person can hold two roles');
  perform pg_temp.ok((select count(*) = 2 from public.academic_years), 'back-to-back years are accepted');
end $$;

-- ---------------------------------------------------------------
-- current_person_id()
-- ---------------------------------------------------------------
do $$
declare
  a constant uuid := '00000000-0000-0000-0000-00000000000a';
begin
  perform pg_temp.ok(pg_temp.person_for('{"email":"student.a@example.com"}') = a, 'known email finds the person');
  perform pg_temp.ok(pg_temp.person_for('{"email":"Student.A@EXAMPLE.com"}') = a, 'letter case does not matter');
  perform pg_temp.ok(pg_temp.person_for('{"email":"nobody@example.com"}') is null, 'unknown email gives null');
  perform pg_temp.ok(pg_temp.person_for('{"email":"left@example.com"}') is null, 'inactive person gives null');
  perform pg_temp.ok(pg_temp.person_for('{}') is null, 'no email claim gives null');
  perform pg_temp.ok(pg_temp.person_for('{"email":""}') is null, 'empty email claim gives null');
  perform pg_temp.ok(pg_temp.person_for('') is null, 'no token gives null');
end $$;

-- ---------------------------------------------------------------
-- Bad data is refused
-- 23505 unique, 23514 check, 23P01 exclusion, 23502 not null, 23503/23001 foreign key
-- ---------------------------------------------------------------
do $$
declare
  a constant text := '''00000000-0000-0000-0000-00000000000a''';
  p1 constant text := '''00000000-0000-0000-0000-000000000001''';
  p2 constant text := '''00000000-0000-0000-0000-000000000002''';
  years constant text := 'insert into public.academic_years (label, starts_on, ends_on';
  person constant text := 'insert into public.people (email, full_name) values ';
  assign constant text := 'insert into public.proctor_assignments (student_id, proctor_id) values ';
begin
  perform pg_temp.refused(years || ') values (''x'', ''2026-08-31'', ''2027-07-31'')',
    '23P01', 'academic_years_no_overlap', 'years sharing one day');
  perform pg_temp.refused(years || ') values (''2024-25'', ''2030-10-01'', ''2031-09-30'')',
    '23505', 'academic_years_label_key', 'duplicate year label');
  perform pg_temp.refused(years || ', sem1_starts_on) values (''x'', ''2030-10-01'', ''2031-09-30'', ''2030-10-01'')',
    '23514', 'academic_years_sem1_pair', 'semester with only a start date');
  perform pg_temp.refused(years || ', sem2_starts_on, sem2_ends_on) values (''x'', ''2030-10-01'', ''2031-09-30'', ''2031-03-01'', ''2031-10-01'')',
    '23514', 'academic_years_sem2_inside', 'semester ending after its year');

  perform pg_temp.refused(person || '(''student.a@example.com'', ''Copy'')',
    '23505', 'people_email_key', 'duplicate email');
  perform pg_temp.refused(person || '(''Student.A@example.com'', ''Copy'')',
    '23514', 'people_email_format', 'email with capital letters');
  perform pg_temp.refused(person || '(''blank@example.com'', ''   '')',
    '23514', 'people_full_name_not_blank', 'blank name');
  perform pg_temp.refused(person || '(''blank@example.com'', null)',
    '23502', '', 'missing name');
  perform pg_temp.refused('update public.people set active = null where id = ' || a,
    '23502', '', 'active set to null');
  perform pg_temp.refused('insert into public.people (email, full_name, cluster) values (''cluster.f@example.com'', ''Cluster F'', ''F'')',
    '23514', 'people_cluster_known', 'unknown cluster');

  perform pg_temp.refused('insert into public.user_roles (person_id, role) values (' || a || ', ''owner'')',
    '23514', 'user_roles_role_known', 'unknown role');

  perform pg_temp.refused(assign || '(' || a || ', ' || p2 || ')',
    '23505', 'proctor_assignments_one_open_idx', 'second open assignment');
  perform pg_temp.refused(assign || '(' || p2 || ', ' || p2 || ')',
    '23514', 'proctor_assignments_not_self', 'being your own proctor');

  -- RESTRICT reports 23503 up to PostgreSQL 17 and 23001 from 18.
  perform pg_temp.refused('delete from public.people where id = ' || p1,
    case when current_setting('server_version_num')::int >= 180000 then '23001' else '23503' end,
    'user_roles_person_id_fkey', 'deleting a person who has history');
end $$;

-- ---------------------------------------------------------------
-- Reassigning keeps history
-- ---------------------------------------------------------------
update public.proctor_assignments set ends_at = '2025-06-01'
  where student_id = '00000000-0000-0000-0000-00000000000a' and ends_at is null;
insert into public.proctor_assignments (student_id, proctor_id, starts_at) values
  ('00000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-000000000002', '2025-06-01');

do $$ begin
  perform pg_temp.ok(
    (select count(*) = 2 and count(*) filter (where ends_at is null) = 1 from public.proctor_assignments),
    'reassigning keeps the old row and opens a new one');
end $$;

rollback;
