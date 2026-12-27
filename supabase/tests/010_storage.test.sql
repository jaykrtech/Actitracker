-- Tests for 010_storage.sql. Run through run.sh. Fake data only. Everything
-- happens in one transaction that is rolled back.
--
-- Signs in as every kind of person and checks which stored files they can
-- read, upload, change and delete. standin.sql only imitates the storage
-- tables: the storage server itself is not tested here.

-- ---------------------------------------------------------------
-- Helpers (temporary, the same as in the 009 test)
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

begin;

-- ---------------------------------------------------------------
-- The bucket, the function and the rules
-- ---------------------------------------------------------------
do $$
declare
  f constant regprocedure := 'public.can_upload_file(text)';
begin
  perform pg_temp.ok(
    (select not public and file_size_limit = 2 * 1024 * 1024
            and allowed_mime_types = array['application/pdf', 'image/jpeg', 'image/png']
     from storage.buckets where id = 'submission-files'),
    'the bucket is private, 2 MB, PDF, JPEG and PNG');
  perform pg_temp.ok(
    (select not public and file_size_limit = 2 * 1024 * 1024
            and allowed_mime_types = array['application/pdf', 'image/jpeg', 'image/png']
     from storage.buckets where id = 'entry-files'),
    'the v1 bucket is as it was');

  perform pg_temp.ok(
    (select p.prosecdef and p.provolatile = 's' and p.proconfig = array['search_path=""']
            and not exists (select 1 from aclexplode(p.proacl) a where a.grantee = 0)
     from pg_proc p where p.oid = f),
    f || ' is security definer, stable, has an empty search_path and is not public');
  perform pg_temp.ok(
    has_function_privilege('authenticated', f, 'EXECUTE')
    and not has_function_privilege('anon', f, 'EXECUTE')
    and not has_function_privilege('service_role', f, 'EXECUTE'), 'only authenticated can execute ' || f);

  -- Every rule names its bucket, so a rule of one bucket cannot open the other.
  perform pg_temp.ok(
    (select array_agg(p.policyname || ' ' || p.cmd order by p.policyname::text collate "C") = array[
       'entry_files_delete_own DELETE', 'entry_files_insert_own INSERT', 'entry_files_select_own SELECT',
       'entry_files_update_own UPDATE', 'submission_files_download SELECT', 'submission_files_upload INSERT']
       and bool_and(p.roles = '{authenticated}')
       and bool_and(coalesce(p.qual, p.with_check) like
         '%bucket_id = ''' || case when p.policyname like 'entry%' then 'entry-files' else 'submission-files' end || '''%')
     from pg_policies p where p.schemaname = 'storage'),
    'storage has the four v1 rules and two v2 rules, and none of v2 is for update or delete');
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

-- 101 and 102 by A, 103 by B, 104 by D, 105 by the student who is an admin,
-- 106 by C, 110 to 112 by A. 101 is approved below, 110 rejected, 111 put on
-- hold and 112 withdrawn.
insert into public.submissions (id, student_id, category_id, activity_id, criteria_id, event_name, event_starts_at)
select pg_temp.id(s), pg_temp.id(student), split_part(rule, '/', 1), split_part(rule, '/', 2), split_part(rule, '/', 3),
       'Event ' || s, '2025-01-10 10:00+05:30'
from (values (101, 10, 'nss_clubs/blood_donation/once_semester'),
             (102, 10, 'patents/patent/filed'),
             (103, 11, 'nss_clubs/blood_donation/once_semester'),
             (104, 13, 'nss_clubs/blood_donation/once_semester'),
             (105, 12, 'nss_clubs/blood_donation/once_semester'),
             (106, 14, 'nss_clubs/blood_donation/once_semester'),
             (110, 10, 'nss_clubs/indec/once_year'),
             (111, 10, 'nss_clubs/indec/once_year'),
             (112, 10, 'nss_clubs/indec/once_year')) v(s, student, rule);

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

update public.submissions
  set status = 'rejected', rejection_reason = 'unreadable', reviewer_id = pg_temp.id(1), reviewed_at = now()
  where id = pg_temp.id(110);
update public.submissions set status = 'on_hold' where id = pg_temp.id(111);
update public.submissions set status = 'withdrawn' where id = pg_temp.id(112);

-- Every listed file is stored. Two more were uploaded by A and not listed: 208
-- for a submission that is not saved yet, 209 for submission 102.
insert into storage.objects (id, bucket_id, name, metadata)
  select id, 'submission-files', storage_path, '{"size": 1000, "mimetype": "application/pdf"}' from public.submission_files;
insert into storage.objects (id, bucket_id, name, metadata) values
  (pg_temp.id(208), 'submission-files', concat_ws('/', pg_temp.id(10), pg_temp.id(108), pg_temp.id(208)), '{"size": 1000, "mimetype": "application/pdf"}'),
  (pg_temp.id(209), 'submission-files', concat_ws('/', pg_temp.id(10), pg_temp.id(102), pg_temp.id(209)), '{"size": 1000, "mimetype": "application/pdf"}'),
  -- Names that the app can never create, and a v1 file. Nobody here may see
  -- them, and they must not break the rules for the other rows.
  (pg_temp.id(290), 'submission-files', 'not/a/uuid', null),
  (pg_temp.id(291), 'submission-files', '', null),
  (pg_temp.id(292), 'entry-files', concat_ws('/', pg_temp.id(10), 'v1.pdf'), null),
  (pg_temp.id(293), 'entry-files', concat_ws('/', pg_temp.id(10), pg_temp.id(102), pg_temp.id(293)), null);

create temp table people_tested (n integer primary key, who text);
insert into people_tested values
  (1, 'proctor 1'), (2, 'proctor 2'), (3, 'the former proctor of A'), (4, 'a proctor without students'),
  (5, 'a person without a role'), (6, 'the admin'), (8, 'the proctor who is an admin'), (10, 'student A'),
  (11, 'student B'), (12, 'the student who is an admin'), (13, 'the deactivated student'),
  (14, 'student C'), (90, 'an unregistered user'), (0, 'a user without an email');

-- ---------------------------------------------------------------
-- Reading. Somebody who is not listed here: nothing.
-- ---------------------------------------------------------------
create temp table expected (n integer primary key, want text[]);
insert into expected values
  (1, array['201', '202', '204', '207']),          -- A and D (deactivated), listed files only
  (2, array['203']),
  (8, array['206']),                               -- as the proctor of C, not as an admin
  (10, array['201', '202', '207', '208', '209']),
  (11, array['203']),
  (12, array['205']),                              -- as a student, not as an admin
  (14, array['206']);

create function pg_temp.check_reading() returns void
language plpgsql as $$
declare
  c record;
  got text[];
begin
  for c in
    select p.n, p.who, coalesce(e.want, '{}') as want
    from people_tested p left join expected e using (n) order by p.n
  loop
    got := pg_temp.seen(c.n, 'select right(id::text, 12)::int::text from storage.objects');
    if got <> c.want then
      raise exception 'FAILED: % reads the stored files %, wanted %', c.who, got, c.want;
    end if;
    raise notice 'ok - % can read the stored files: %', c.who, case when got = '{}' then 'none' else got::text end;
  end loop;
end $$;

do $$ begin
  perform pg_temp.check_reading();
  perform set_config('role', 'anon', true);
  perform pg_temp.ok((select count(*) = 0 from storage.objects), 'anon can read no stored file');
  perform set_config('role', 'none', true);
end $$;

savepoint unchanged;
update public.proctor_assignments set ends_at = now() where id = pg_temp.id(52);
insert into public.proctor_assignments (student_id, proctor_id) values (pg_temp.id(10), pg_temp.id(2));
update expected set want = array['204'] where n = 1;
update expected set want = array['201', '202', '203', '207'] where n = 2;
do $$ begin
  perform pg_temp.ok(true, 'A now belongs to proctor 2');
  perform pg_temp.check_reading();
end $$;
rollback to unchanged;

update public.proctor_assignments set ends_at = now() where id = pg_temp.id(52);
insert into public.proctor_assignments (student_id, proctor_id) values (pg_temp.id(10), pg_temp.id(5));
update expected set want = array['204'] where n = 1;
do $$ begin
  perform pg_temp.ok(true, 'A is now assigned to person 5, who has no proctor role');
  perform pg_temp.check_reading();
end $$;
rollback to unchanged;

delete from public.user_roles where person_id = pg_temp.id(1);
delete from expected where n = 1;
do $$ begin
  perform pg_temp.ok(true, 'proctor 1 has now lost the role');
  perform pg_temp.check_reading();
end $$;
rollback to unchanged;

-- ---------------------------------------------------------------
-- Uploading
-- ---------------------------------------------------------------

-- Tries an upload and undoes it. Every refusal must be this one, which is what
-- a rule that says no gives. Any other error means that the rule broke.
create function pg_temp.upload(n integer, path text, allowed boolean, label text,
                               bucket text default 'submission-files', as_role text default 'authenticated') returns void
language plpgsql as $$
declare
  got text := pg_temp.error_of(n, as_role, format(
    'do $do$ begin insert into storage.objects (bucket_id, name, metadata) values (%L, %L, ''{"size": 1000, "mimetype": "image/png"}''); '
    'raise exception ''uploaded''; end $do$', bucket, path));
  want constant text := case when allowed then 'P0001 uploaded'
    else '42501 new row violates row-level security policy for table "objects"' end;
begin
  if got <> want then
    raise exception 'FAILED: % (got %)', label, got;
  end if;
  raise notice 'ok - upload % - %', case when allowed then 'allowed' else 'refused' end, label;
end $$;

do $$
declare
  p record;
  bad text;
  a constant text := pg_temp.id(10);
  b constant text := pg_temp.id(11);
  file constant text := 'abcdef00-0000-4000-8000-0000000000ff';
  fresh constant text := pg_temp.id(150) || '/' || file;
begin
  perform pg_temp.upload(10, a || '/' || fresh, true, 'A, for a submission that is not saved yet');
  perform pg_temp.upload(10, concat_ws('/', a, pg_temp.id(102), file), true, 'A, for a pending submission');
  perform pg_temp.upload(10, concat_ws('/', a, pg_temp.id(110), file), true, 'A, for a rejected submission');
  perform pg_temp.upload(10, concat_ws('/', a, pg_temp.id(111), file), true, 'A, for a submission on hold');
  perform pg_temp.upload(10, concat_ws('/', a, pg_temp.id(101), file), false, 'A, for an approved submission');
  perform pg_temp.upload(10, concat_ws('/', a, pg_temp.id(112), file), false, 'A, for a withdrawn submission');
  perform pg_temp.upload(10, concat_ws('/', a, pg_temp.id(103), file), false, 'A, own folder but the submission of B');
  perform pg_temp.upload(10, b || '/' || fresh, false, 'A, into the folder of B');
  perform pg_temp.upload(10, concat_ws('/', b, pg_temp.id(103), file), false, 'A, into the folder and submission of B');
  perform pg_temp.upload(10, a || '/' || fresh, false, 'A, into the v1 bucket', 'entry-files');

  -- Everybody: their own folder, and the folder of A.
  for p in select t.n, t.who, coalesce(t.n in (10, 11, 12, 14), false) as student from people_tested t order by t.n loop
    perform pg_temp.upload(p.n, pg_temp.id(p.n) || '/' || fresh, p.student, p.who || ', into their own folder');
    if p.n <> 10 then
      perform pg_temp.upload(p.n, a || '/' || fresh, false, p.who || ', into the folder of A');
      perform pg_temp.upload(p.n, concat_ws('/', a, pg_temp.id(102), file), false, p.who || ', for a submission of A');
    end if;
  end loop;
  perform pg_temp.upload(null, a || '/' || fresh, false, 'anon', 'submission-files', 'anon');

  -- Badly formed paths, all starting with the folder of A where possible.
  foreach bad in array array[
    '', '/', '//', 'x', a, a || '/', a || '/' || file, a || '/' || fresh || '/', '/' || a || '/' || fresh,
    a || '/' || fresh || '/' || file, a || '//' || file, a || '/' || fresh || '.pdf', a || '/' || upper(fresh),
    a || '/' || fresh || E'\n', ' ' || a || '/' || fresh, a || E'\n/' || fresh, a || '/../' || b,
    a || '/' || pg_temp.id(150) || '/..', a || '/not-a-uuid/' || file, a || '/' || pg_temp.id(150) || '/not-a-uuid',
    a || '/' || replace(fresh, '-', ''), a || '/{' || pg_temp.id(150) || '}/' || file, replace(a || '/' || fresh, '/', '\'),
    a || '/' || pg_temp.id(150) || '/g' || substr(file, 2), null
  ] loop
    perform pg_temp.upload(10, bad, false, 'badly formed path ' || coalesce(quote_literal(bad), 'null'));
  end loop;
end $$;

-- ---------------------------------------------------------------
-- Nobody replaces, moves or deletes a file
-- ---------------------------------------------------------------
do $$
declare
  p record;
  before text := (select md5(string_agg(o::text, '|' order by o.id)) from storage.objects o);
  changed bigint;
begin
  for p in
    select n, 'authenticated' as as_role, who from people_tested
    union all select 0, 'anon', 'anon'
    order by 1
  loop
    perform set_config('request.jwt.claims',
      case when p.n = 0 then '{}' else format('{"email":"person.%s@example.com"}', p.n) end, true);
    perform set_config('role', p.as_role, true);
    update storage.objects set metadata = '{}';
    get diagnostics changed = row_count;
    perform set_config('role', 'none', true);
    perform pg_temp.ok(changed = 0, p.who || ' can change no stored file');

    perform set_config('role', p.as_role, true);
    delete from storage.objects;
    get diagnostics changed = row_count;
    perform set_config('role', 'none', true);
    perform pg_temp.ok(changed = 0, p.who || ' can delete no stored file');
  end loop;
  perform set_config('request.jwt.claims', '', true);

  perform pg_temp.ok(
    pg_temp.error_of(10, 'authenticated', format(
      'insert into storage.objects (bucket_id, name) values (''submission-files'', %L)',
      concat_ws('/', pg_temp.id(10), pg_temp.id(102), pg_temp.id(202)))) like '23505 %',
    'uploading to a path that is taken is refused');
  perform pg_temp.ok(
    pg_temp.error_of(10, 'authenticated', format(
      'insert into storage.objects (bucket_id, name) values (''submission-files'', %L) '
      'on conflict (bucket_id, name) do update set metadata = ''{}''',
      concat_ws('/', pg_temp.id(10), pg_temp.id(102), pg_temp.id(202)))) like '42501 %',
    'and so is replacing the file there');
  perform pg_temp.ok(
    before = (select md5(string_agg(o::text, '|' order by o.id)) from storage.objects o),
    'every stored file is exactly as it was');
end $$;

-- ---------------------------------------------------------------
-- Speed: 2,000 students with 10 files each, 40 of them with proctor 4. The
-- triggers and foreign keys are off while the rows are added.
-- ---------------------------------------------------------------
set local session_replication_role = replica;
insert into public.people (id, email, full_name)
  select pg_temp.id(n), format('person.%s@example.com', n), 'Person ' || n from generate_series(10001, 12000) n;
insert into public.user_roles (person_id, role)
  select pg_temp.id(n), 'student' from generate_series(10001, 12000) n;
insert into public.proctor_assignments (student_id, proctor_id)
  select pg_temp.id(n), pg_temp.id(case when n <= 10040 then 4 else 3 end) from generate_series(10001, 12000) n;
insert into public.submissions (id, student_id, category_id, activity_id, criteria_id, event_name, event_starts_at)
  select pg_temp.id(100000 + i), pg_temp.id(10001 + i % 2000), 'nss_clubs', 'blood_donation', 'once_semester', 'Event', '2025-01-01'
  from generate_series(0, 19999) i;
insert into public.submission_files (id, submission_id, kind, storage_path, original_name, mime_type, size_bytes)
  select pg_temp.id(200000 + i), pg_temp.id(100000 + i), 'certificate',
         concat_ws('/', pg_temp.id(10001 + i % 2000), pg_temp.id(100000 + i), pg_temp.id(200000 + i)), 'c.pdf', 'application/pdf', 1000
  from generate_series(0, 19999) i;
insert into storage.objects (id, bucket_id, name)
  select id, 'submission-files', storage_path from public.submission_files where id >= pg_temp.id(200000);
set local session_replication_role = origin;
analyze public.people, public.user_roles, public.proctor_assignments, public.submissions, public.submission_files, storage.objects;

do $$
declare
  c record;
  started timestamptz;
  took numeric;
  got integer;
begin
  for c in
    select * from (values
      (4, 'proctor, one stored file of a student', format('select name from storage.objects where bucket_id = ''submission-files'' and name = %L',
         concat_ws('/', pg_temp.id(10001), pg_temp.id(100000), pg_temp.id(200000))), 1),
      (4, 'proctor, one stored file of another student', format('select name from storage.objects where bucket_id = ''submission-files'' and name = %L',
         concat_ws('/', pg_temp.id(10041), pg_temp.id(100040), pg_temp.id(200040))), 0),
      (4, 'proctor, every stored file', 'select name from storage.objects', 400),
      (10001, 'student, every stored file', 'select name from storage.objects', 10)) v(n, label, query, want)
  loop
    started := clock_timestamp();
    got := cardinality(pg_temp.seen(c.n, c.query));
    took := round(extract(epoch from clock_timestamp() - started) * 1000, 1);
    raise notice 'time - %: % ms, % rows', c.label, took, got;
    perform pg_temp.ok(got = c.want and took < 2000, format('%s: %s rows, under 2 seconds', c.label, c.want));
  end loop;
end $$;

rollback;
