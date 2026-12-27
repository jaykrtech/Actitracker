-- What the app users can reach in the public schema. Run through run.sh.
--
-- Everything open to anon or authenticated is on a list below. A new table,
-- view, sequence or function that is open and not listed fails this test, and
-- so does a line that is no longer true. Before adding a line, make sure that
-- the opening is intended and that another test checks who sees what.
--
-- In the tables list, "columns" means a right on some columns only.

create function pg_temp.same(got text[], want text[], label text) returns void
language plpgsql as $$
declare
  extra text;
  missing text;
begin
  select string_agg(x, ', ' order by x) into extra from unnest(got) x where x <> all (want);
  select string_agg(x, ', ' order by x) into missing from unnest(want) x where x <> all (got);
  if extra is not null or missing is not null then
    raise exception 'FAILED: % (open but not listed: %; listed but not open: %)',
      label, coalesce(extra, 'none'), coalesce(missing, 'none');
  end if;
  raise notice 'ok - %', label;
end $$;

create function pg_temp.check_exposure() returns void
language plpgsql as $$
declare
  got text[];
  v2_tables constant text[] := array[
    'academic_years', 'people', 'user_roles', 'proctor_assignments',
    'rule_sets', 'rule_groups', 'rule_categories', 'rule_activities', 'rule_criteria', 'rule_assignments',
    'rejection_reasons', 'submissions', 'submission_files', 'audit_log', 'settings',
    'year_locks', 'year_lock_exceptions'];
begin
  -- Tables, views and the like. MAINTAIN exists from PostgreSQL 17.
  select coalesce(array_agg(format('%s %s %s', r, right_name, c.relname)), '{}') into got
  from pg_class c
  cross join unnest(array['anon', 'authenticated']) r
  cross join unnest(array['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER', 'MAINTAIN']) right_name
  where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm', 'f')
    and has_table_privilege(r, c.oid, right_name);

  select got || coalesce(array_agg(format('%s %s %s columns', r, right_name, c.relname)), '{}') into got
  from pg_class c
  cross join unnest(array['anon', 'authenticated']) r
  cross join unnest(array['SELECT', 'INSERT', 'UPDATE', 'REFERENCES']) right_name
  where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm', 'f')
    and has_any_column_privilege(r, c.oid, right_name) and not has_table_privilege(r, c.oid, right_name);

  perform pg_temp.same(got,
    array['authenticated SELECT entries', 'authenticated INSERT entries', 'authenticated DELETE entries',
          'authenticated UPDATE entries columns']
    || (select array_agg('authenticated SELECT ' || t) from unnest(v2_tables) t),
    'the tables and views open to app users are the listed ones');

  select coalesce(array_agg(format('%s %s', r, c.relname)), '{}') into got
  from pg_class c cross join unnest(array['anon', 'authenticated']) r
  where c.relnamespace = 'public'::regnamespace and c.relkind = 'S'
    and has_sequence_privilege(r, c.oid, 'USAGE, SELECT, UPDATE');
  perform pg_temp.same(got, '{}', 'no sequence is open to app users');

  select coalesce(array_agg(format('%s %s', r, p.oid::regprocedure)), '{}') into got
  from pg_proc p cross join unnest(array['anon', 'authenticated']) r
  where p.pronamespace = 'public'::regnamespace and has_function_privilege(r, p.oid, 'EXECUTE');
  perform pg_temp.same(got, array[
      -- v1. set_updated_at is a trigger function and cannot be called.
      'anon keep_alive()', 'authenticated keep_alive()',
      'anon is_college_user()', 'authenticated is_college_user()',
      'anon set_updated_at()', 'authenticated set_updated_at()',
      -- Who is signed in
      'authenticated current_user_id()', 'authenticated current_user_email()', 'authenticated current_person_id()',
      -- Gives only a version number, also to somebody who is not registered
      'authenticated rule_set_for_admission_year(integer)',
      -- 009 and 010
      'authenticated has_role(text)', 'authenticated is_registered()',
      'authenticated my_student_ids()', 'authenticated my_proctor_id()',
      'authenticated get_student_points(uuid)', 'authenticated can_upload_file(text)',
      -- 011: every change to a submission
      'authenticated submit_submission(uuid,text,text,text,text,timestamp with time zone,jsonb,date,numeric,numeric,uuid)',
      'authenticated resend_submission(uuid,integer,text,text,text,text,timestamp with time zone,date,numeric,numeric,uuid,jsonb,text)',
      'authenticated withdraw_submission(uuid,integer)', 'authenticated preview_approval(uuid,numeric)',
      'authenticated approve_submission(uuid,integer,numeric,text)',
      'authenticated reject_submission(uuid,integer,text,text)',
      -- 012: year locks
      'authenticated lock_year(uuid,integer)', 'authenticated unlock_year(uuid,integer,text)',
      'authenticated open_exception(uuid,uuid,text)', 'authenticated close_exception(uuid,uuid)',
      'authenticated date_is_locked(uuid,date)'],
    'the functions open to app users are the listed ones');

  select coalesce(array_agg(c.relname::text), '{}') into got
  from pg_class c
  where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p') and not c.relrowsecurity;
  perform pg_temp.same(got, '{}', 'every table has row level security');

  select coalesce(array_agg(format('%s on %s', p.policyname, p.tablename)), '{}') into got
  from pg_policies p
  where p.schemaname = 'public' and p.tablename <> 'entries'
    and (p.cmd <> 'SELECT' or p.roles <> '{authenticated}' or p.permissive <> 'PERMISSIVE');
  perform pg_temp.same(got, '{}', 'every v2 policy is for reading, for signed-in users');
end $$;

do $$ begin
  perform pg_temp.check_exposure();
end $$;

-- The check itself must fail for something new. Everything is undone.
do $$
declare
  c record;
  got text;
begin
  for c in
    select * from (values
      ('a table with one readable column',
       'create table public.new_thing (id integer, other integer); alter table public.new_thing enable row level security; '
       'revoke all on public.new_thing from anon, authenticated; grant select (id) on public.new_thing to anon',
       'open but not listed: anon SELECT new_thing columns;'),
      ('a view',
       'create view public.new_thing as select 1 as x; revoke all on public.new_thing from anon, authenticated; '
       'grant select on public.new_thing to authenticated',
       'open but not listed: authenticated SELECT new_thing;'),
      ('a function without any grant or revoke',
       'create function public.new_thing() returns integer language sql as ''select 1''',
       'open but not listed: anon new_thing(), authenticated new_thing();'),
      ('a direct insert right',
       'grant insert on public.submissions to authenticated',
       'open but not listed: authenticated INSERT submissions;'),
      ('a closed table without row level security',
       'create table public.new_thing (id integer); revoke all on public.new_thing from anon, authenticated',
       'open but not listed: new_thing;')) v(label, statement, want)
  loop
    got := 'no error';
    begin
      execute c.statement;
      perform pg_temp.check_exposure();
      raise exception 'not noticed';
    exception when others then
      got := sqlerrm;
    end;
    if position(c.want in got) = 0 then
      raise exception 'FAILED: % must be noticed (got %)', c.label, got;
    end if;
    raise notice 'ok - noticed: %', c.label;
  end loop;
end $$;
