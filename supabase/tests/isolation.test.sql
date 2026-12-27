-- V2-11, the writing half: who may change what. Run through run.sh. Fake data
-- only. Everything happens in one transaction that is rolled back. The reading
-- half is in the 009 and 010 tests, the two-session cases in 011 and 012.
--
-- The people are the same as in the 009 test.

-- ---------------------------------------------------------------
-- Helpers (temporary, the first ones are the same as in the 011 test)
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

create function pg_temp.claims(n integer) returns text
language sql as $$
  select case when n = 0 then '{}' else format('{"email":"person.%s@example.com"}', n) end;
$$;

-- Call a function as person n. The call must succeed.
create function pg_temp.call(n integer, expression text) returns jsonb
language plpgsql as $$
declare
  result jsonb;
begin
  perform set_config('request.jwt.claims', pg_temp.claims(n), true);
  perform set_config('role', 'authenticated', true);
  execute 'select ' || expression into result;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  return result;
end $$;

-- The call as person n must be refused with exactly this code, and nothing in
-- the submissions, files and log may change.
create function pg_temp.refused(n integer, expression text, want text, label text) returns void
language plpgsql as $$
declare
  got text := 'no error';
  state text;
  detail text;
  before text := pg_temp.fingerprint();
begin
  begin
    perform pg_temp.call(n, expression);
  exception when others then
    get stacked diagnostics state = returned_sqlstate, detail = pg_exception_detail;
    got := coalesce(nullif(detail, ''), state);
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  if got <> want then
    raise exception 'FAILED: % (wanted %, got %)', label, want, got;
  end if;
  if pg_temp.fingerprint() <> before then
    raise exception 'FAILED: % changed something', label;
  end if;
  raise notice 'ok - refused (%): %', want, label;
end $$;

create function pg_temp.fingerprint() returns text
language sql as $$
  select concat_ws(' ',
    (select md5(coalesce(string_agg(s::text, '|' order by s.id), '')) from public.submissions s),
    (select md5(coalesce(string_agg(f::text, '|' order by f.id), '')) from public.submission_files f),
    (select count(*) from public.audit_log));
$$;

-- A file in storage, as the storage server records it.
create function pg_temp.stored(student integer, submission integer, file integer,
                               metadata jsonb default '{"size": 1000, "mimetype": "application/pdf"}') returns void
language sql as $$
  insert into storage.objects (bucket_id, name, metadata)
  values ('submission-files', concat_ws('/', pg_temp.id(student), pg_temp.id(submission), pg_temp.id(file)), metadata);
$$;

create function pg_temp.file(file integer, kind text default 'certificate') returns jsonb
language sql as $$
  select jsonb_build_object('id', pg_temp.id(file), 'kind', kind, 'name', 'file.pdf');
$$;

-- The submit call. rule is category/activity/criteria.
create function pg_temp.submitting(
  submission integer, rule text, starts text default '2025-01-10 10:00+05:30', files jsonb default null,
  extra text default '') returns text
language sql as $$
  select format('public.submit_submission(%L, %L, %L, %L, %L, %L, %L%s)',
    pg_temp.id(submission), split_part(rule, '/', 1), split_part(rule, '/', 2), split_part(rule, '/', 3),
    'Event ' || submission, starts,
    coalesce(files, jsonb_build_array(pg_temp.file(submission + 1000))), extra);
$$;

-- Upload a certificate (file number submission + 1000) and submit.
create function pg_temp.submit(student integer, submission integer, rule text,
                               starts text default '2025-01-10 10:00+05:30', extra text default '') returns jsonb
language plpgsql as $$
begin
  perform pg_temp.stored(student, submission, submission + 1000);
  return pg_temp.call(student, pg_temp.submitting(submission, rule, starts, null, extra));
end $$;

create function pg_temp.row_of(submission integer) returns public.submissions
language sql as $$ select s from public.submissions s where s.id = pg_temp.id(submission) $$;

create function pg_temp.v(submission integer) returns integer
language sql as $$ select version from public.submissions where id = pg_temp.id(submission) $$;

create function pg_temp.status(submission integer) returns text
language sql as $$ select status from public.submissions where id = pg_temp.id(submission) $$;

create function pg_temp.approving(submission integer, points numeric, note text default null,
                                  version integer default null) returns text
language sql as $$
  select format('public.approve_submission(%L, %s, %L, %L)',
    pg_temp.id(submission), coalesce(version, pg_temp.v(submission), 1), points, note);
$$;

create function pg_temp.rejecting(submission integer, reason text default 'wrong_certificate',
                                  note text default null, version integer default null) returns text
language sql as $$
  select format('public.reject_submission(%L, %s, %L, %L)',
    pg_temp.id(submission), coalesce(version, pg_temp.v(submission), 1), reason, note);
$$;

create function pg_temp.withdrawing(submission integer, version integer default null) returns text
language sql as $$
  select format('public.withdraw_submission(%L, %s)',
    pg_temp.id(submission), coalesce(version, pg_temp.v(submission), 1));
$$;

-- Resend with the saved details, changed by "changes".
create function pg_temp.resending(submission integer, changes jsonb default '{}', files jsonb default null,
                                  note text default null, version integer default null) returns text
language sql as $$
  select format('public.resend_submission(%L, %s, %L, %L, %L, %L, %L, %L, %L, %L, %L, %L, %L)',
    s.id, coalesce(resending.version, s.version), r.category_id, r.activity_id, r.criteria_id, r.event_name,
    r.event_starts_at, r.event_ends_on, r.units, r.claimed_points, r.supersedes_id, files, note)
  from public.submissions s,
       lateral jsonb_populate_record(s, changes) r
  where s.id = pg_temp.id(submission);
$$;

-- The counted total of a student, as an admin sees it.
create function pg_temp.counted(student integer) returns numeric
language sql as $$
  select (pg_temp.call(6, format('public.get_student_points(%L)', pg_temp.id(student)))
          -> 'totals' ->> 'counted')::numeric;
$$;

-- What a call as person n would answer: "ok" or the refusal. Nothing is kept.
-- n null means not signed in.
create function pg_temp.try(n integer, expression text) returns text
language plpgsql as $$
declare
  got text;
  state text;
  detail text;
  result text;
begin
  begin
    perform set_config('request.jwt.claims', case when n is null then '{}' else pg_temp.claims(n) end, true);
    perform set_config('role', case when n is null then 'anon' else 'authenticated' end, true);
    execute 'select (' || expression || ')::text' into result;
    raise exception using errcode = 'TRY00', message = 'undo';
  exception
    when sqlstate 'TRY00' then
      got := 'ok';
    when others then
      get stacked diagnostics state = returned_sqlstate, detail = pg_exception_detail;
      got := case when state = 'P0001' and detail <> '' then detail else state end;
  end;
  perform set_config('role', 'none', true);
  perform set_config('request.jwt.claims', '', true);
  return got;
end $$;

-- Every person, and "not signed in": the listed ones get "ok", the others the
-- refusal that "refusals" gives for them. Not signed in is always 42501.
create function pg_temp.only(allowed integer[], expression text, refusal text, label text,
                             other jsonb default '{}') returns void
language plpgsql as $$
declare
  n integer;
  got text;
  want text;
begin
  foreach n in array array[1, 2, 3, 4, 5, 6, 8, 10, 11, 12, 13, 14, 90, 0, null] loop
    want := case
      when n is null then '42501'
      when n = any (allowed) then 'ok'
      else coalesce(other ->> n::text, refusal) end;
    got := pg_temp.try(n, expression);
    if got <> want then
      raise exception 'FAILED: % by person % (wanted %, got %)', label, coalesce(n::text, 'anon'), want, got;
    end if;
  end loop;
  raise notice 'ok - %: only %', label, allowed;
end $$;

-- Do something as person n and check that every new log row names them.
create function pg_temp.act(n integer, expression text, log_rows integer, label text) returns jsonb
language plpgsql as $$
declare
  log_end bigint := (select coalesce(max(id), 0) from public.audit_log);
  result jsonb;
begin
  result := pg_temp.call(n, expression);
  perform pg_temp.ok(
    (select count(*) = log_rows and coalesce(bool_and(actor_id = pg_temp.id(n)), true)
     from public.audit_log where id > log_end),
    format('%s: %s log rows, all by person %s', label, log_rows, n));
  return result;
end $$;

begin;

-- ---------------------------------------------------------------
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

-- Pending: 110 (A), 111 (B), 112 (C), 113 (D), 114 (person 12).
-- Rejected: 120 (A), 121 (B), 124 (person 12), 122 (C).
insert into public.submissions (id, student_id, category_id, activity_id, criteria_id, event_name, event_starts_at)
select pg_temp.id(s), pg_temp.id(student), 'patents', 'patent', 'filed', 'Event ' || s, '2025-01-10 10:00+05:30'
from (values (110, 10), (111, 11), (112, 14), (113, 13), (114, 12), (120, 10), (121, 11), (122, 14), (124, 12))
  v(s, student);
insert into public.submission_files (id, submission_id, kind, storage_path, original_name, mime_type, size_bytes)
select pg_temp.id(1000 + right(s.id::text, 12)::int), s.id, 'certificate',
       concat_ws('/', s.student_id, s.id, pg_temp.id(1000 + right(s.id::text, 12)::int)), 'c.pdf', 'application/pdf', 1000
from public.submissions s;
update public.submissions
  set status = 'rejected', rejection_reason = 'unreadable', reviewer_id = pg_temp.id(6), reviewed_at = now()
  where event_name in ('Event 120', 'Event 121', 'Event 122', 'Event 124');

-- ---------------------------------------------------------------
-- Every function, everybody
-- ---------------------------------------------------------------
do $$
declare
  students constant integer[] := array[10, 11, 12, 14];
  c record;
  n integer;
  got text;
  want text;
begin
  -- Submit: everybody sends their own id and their own file.
  foreach n in array array[1, 2, 3, 4, 5, 6, 8, 10, 11, 12, 13, 14, 90, 0] loop
    perform pg_temp.stored(n, 400 + n, 500 + n);
    want := case when n = any (students) then 'ok' else 'not_allowed' end;
    got := pg_temp.try(n, pg_temp.submitting(400 + n, 'patents/patent/filed', '2025-01-10',
                                             jsonb_build_array(pg_temp.file(500 + n))));
    if got <> want then
      raise exception 'FAILED: submit by person % (wanted %, got %)', n, want, got;
    end if;
  end loop;
  perform pg_temp.ok(
    pg_temp.try(null, pg_temp.submitting(400, 'patents/patent/filed')) = '42501',
    'submit: only the active students 10, 11, 12 and 14');

  -- Resend and withdraw: the owner only. Other students cannot tell the
  -- submission from one that does not exist.
  for c in select * from (values (10, 120, 110), (11, 121, 111), (14, 122, 112), (12, 124, 114)) v(owner, rejected, pending) loop
    perform pg_temp.only(array[c.owner], pg_temp.resending(c.rejected, '{}', null, 'x'), 'not_allowed',
      'resend ' || c.rejected,
      (select jsonb_object_agg(s::text, 'submission_not_found') from unnest(students) s where s <> c.owner));
    perform pg_temp.only(array[c.owner], pg_temp.withdrawing(c.pending), 'not_allowed', 'withdraw ' || c.pending,
      (select jsonb_object_agg(s::text, 'submission_not_found') from unnest(students) s where s <> c.owner));
  end loop;

  -- Approve, reject and preview: the current proctor only. Student 12 has none.
  for c in select * from (values (110, array[1]), (111, array[2]), (112, array[8]), (113, array[1]), (114, '{}'::int[]))
           v(submission, allowed) loop
    perform pg_temp.only(c.allowed, pg_temp.approving(c.submission, 10), 'not_allowed', 'approve ' || c.submission,
      '{"1": "submission_not_found", "2": "submission_not_found", "3": "submission_not_found", '
      '"4": "submission_not_found", "8": "submission_not_found"}');
    perform pg_temp.only(c.allowed, pg_temp.rejecting(c.submission), 'not_allowed', 'reject ' || c.submission,
      '{"1": "submission_not_found", "2": "submission_not_found", "3": "submission_not_found", '
      '"4": "submission_not_found", "8": "submission_not_found"}');
    perform pg_temp.only(c.allowed, format('public.preview_approval(%L, 10)', pg_temp.id(c.submission)), 'not_allowed',
      'preview ' || c.submission,
      '{"1": "submission_not_found", "2": "submission_not_found", "3": "submission_not_found", '
      '"4": "submission_not_found", "8": "submission_not_found"}');
  end loop;

  -- Is a date locked: the student and their current proctor.
  for c in select * from (values (10, array[10, 1]), (11, array[11, 2]), (14, array[14, 8]), (13, array[1]),
                                 (12, array[12]), (1, '{}'::int[]), (99, '{}')) v(student, allowed) loop
    perform pg_temp.only(c.allowed, format('public.date_is_locked(%L, ''2025-11-01'')', pg_temp.id(c.student)),
      'student_not_found', 'date_is_locked for ' || c.student);
  end loop;
end $$;

-- Year functions: the admins 6, 8 and 12. 62 is locked for 2024 with an
-- exception for A; 61 is not locked.
savepoint years;
insert into public.year_locks (id, academic_year_id, admission_year, locked_by)
  values (pg_temp.id(71), pg_temp.id(62), 2024, pg_temp.id(6));
insert into public.year_lock_exceptions (year_lock_id, student_id, reason, opened_by)
  values (pg_temp.id(71), pg_temp.id(10), 'x', pg_temp.id(6));
do $$
declare
  admins constant integer[] := array[6, 8, 12];
begin
  perform pg_temp.only(admins, format('public.lock_year(%L, 2024)', pg_temp.id(61)), 'not_allowed', 'lock a year');
  perform pg_temp.only(admins, format('public.unlock_year(%L, 2024, ''x'')', pg_temp.id(62)), 'not_allowed', 'unlock a year');
  perform pg_temp.only(admins, format('public.open_exception(%L, %L, ''x'')', pg_temp.id(62), pg_temp.id(11)),
    'not_allowed', 'open an exception');
  perform pg_temp.only(admins, format('public.close_exception(%L, %L)', pg_temp.id(62), pg_temp.id(10)),
    'not_allowed', 'close an exception');
end $$;
rollback to years;

-- The internal functions: nobody.
do $$
declare
  call text;
  n integer;
begin
  foreach call in array array[
    'public.refuse(''x'')', 'public.lock_student(null)', 'public.year_is_locked(null, null)', 'public.acting_student()',
    'public.reconcile_on_hold(null)', 'public.lock_for_decision(null)', 'public.read_submission_files(null, null, null)',
    'public.acting_admin()', 'public.lock_batch(null, null)', 'public.undecided_in_year(null, null)'
  ] loop
    foreach n in array array[1, 6, 8, 10, 90, null] loop
      if pg_temp.try(n, call) <> '42501' then
        raise exception 'FAILED: person % can call %', n, call;
      end if;
    end loop;
  end loop;
  perform pg_temp.ok(true, 'nobody can call the internal functions');
end $$;

-- ---------------------------------------------------------------
-- A student cannot set status, points, reviewer or timestamps in any way
-- ---------------------------------------------------------------
do $$
declare
  statement text;
  a jsonb;
  s public.submissions;
  before text := pg_temp.fingerprint();
begin
  foreach statement in array array[
    'update public.submissions set status = ''approved''', 'update public.submissions set awarded_points = 10',
    'update public.submissions set reviewer_id = student_id', 'update public.submissions set reviewed_at = now()',
    'update public.submissions set created_at = now()', 'update public.submissions set updated_at = now()',
    'update public.submissions set version = 1', 'insert into public.submissions default values',
    'delete from public.submissions', 'update public.submission_files set replaced_at = now()',
    'insert into public.submission_files default values', 'update public.audit_log set actor_id = null',
    'insert into public.year_locks default values', 'update public.people set admission_year = 2000'
  ] loop
    perform set_config('request.jwt.claims', pg_temp.claims(10), true);
    perform set_config('role', 'authenticated', true);
    begin
      execute statement;
      raise exception 'FAILED: a student ran %', statement;
    exception when insufficient_privilege then
      null;
    end;
    perform set_config('role', 'none', true);
  end loop;
  perform pg_temp.ok(pg_temp.fingerprint() = before, 'every direct change is refused');

  perform pg_temp.ok(
    not exists (
      select 1 from pg_proc p, unnest(p.proargnames) arg
      where p.pronamespace = 'public'::regnamespace and p.proname in (
        'submit_submission', 'resend_submission', 'withdraw_submission')
        and arg ~ '(status|awarded|reviewer|reviewed|created|updated|flags|decision|rejection)'),
    'no student function takes a status, award, reviewer or time of a record');
  perform pg_temp.stored(10, 130, 1130);
  perform pg_temp.ok(
    pg_temp.try(10, pg_temp.submitting(130, 'patents/patent/filed', '2025-01-10', null, ', p_status => ''approved''')) = '42883',
    'and an extra argument does not exist');

  a := pg_temp.call(10, pg_temp.submitting(130, 'patents/patent/filed', '2025-01-10', null, ', p_claimed_points => 20'));
  s := pg_temp.row_of(130);
  perform pg_temp.ok(
    s.status = 'pending' and s.awarded_points is null and s.reviewer_id is null and s.reviewed_at is null
    and s.created_at = now() and s.flags = '{}' and s.claimed_points = 20,
    'a claim of 20 sets no points');
end $$;

-- ---------------------------------------------------------------
-- Reassigning A from proctor 1 to proctor 2
-- ---------------------------------------------------------------
do $$
declare
  call text;
  log_before text;
begin
  perform pg_temp.call(1, pg_temp.approving(130, 10));
  select string_agg(l::text, '|' order by l.id) into log_before from public.audit_log l;

  update public.proctor_assignments set ends_at = now() where id = pg_temp.id(52);
  insert into public.proctor_assignments (id, student_id, proctor_id) values (pg_temp.id(56), pg_temp.id(10), pg_temp.id(2));

  perform pg_temp.ok(
    (pg_temp.row_of(130)).reviewer_id = pg_temp.id(1)
    and (select string_agg(l::text, '|' order by l.id) from public.audit_log l) = log_before,
    'the history stays as it was');
  foreach call in array array[
    pg_temp.approving(110, 10), pg_temp.rejecting(110), pg_temp.rejecting(130),
    format('public.preview_approval(%L, 10)', pg_temp.id(110)),
    format('public.date_is_locked(%L, ''2025-01-10'')', pg_temp.id(10))
  ] loop
    perform pg_temp.ok(pg_temp.try(1, call) in ('submission_not_found', 'student_not_found'),
      'the old proctor can no longer: ' || split_part(call, '(', 1));
  end loop;
  perform pg_temp.ok(
    (pg_temp.call(2, '(select jsonb_agg(event_name order by event_name) from public.submissions '
                     'where status = ''pending'' and student_id = ''' || pg_temp.id(10) || ''')'))
      = '["Event 110"]',
    'the pending submission is with the new proctor');
  perform pg_temp.call(2, pg_temp.approving(110, 10));
  perform pg_temp.call(2, pg_temp.rejecting(130));
  perform pg_temp.ok(pg_temp.status(110) = 'approved' and pg_temp.status(130) = 'rejected',
    'who can decide it, and change the earlier decision');
end $$;

-- ---------------------------------------------------------------
-- The log, over one whole story. C: 141 INDEC (20), 142 book drive (5), both
-- nss_clubs, cap 20.
-- ---------------------------------------------------------------
do $$
declare
  a jsonb;
begin
  perform pg_temp.stored(14, 141, 1141);
  perform pg_temp.stored(14, 142, 1142);
  -- A row and its file: the row is logged when added and when the file raises
  -- its version, the file once.
  perform pg_temp.act(14, pg_temp.submitting(141, 'nss_clubs/indec/once_year'), 3, 'submit 141');
  perform pg_temp.act(14, pg_temp.submitting(142, 'nss_clubs/book_drive/coordinator'), 3, 'submit 142');

  -- The decision and the submission that moves.
  perform pg_temp.act(8, pg_temp.approving(141, 20), 2, 'approve 141, 142 goes on hold');
  perform pg_temp.ok(pg_temp.status(142) = 'on_hold', 'on hold');
  perform pg_temp.act(8, pg_temp.rejecting(141), 2, 'the approval is turned into a rejection, 142 comes back');
  perform pg_temp.ok(pg_temp.status(142) = 'pending', 'pending again');

  perform pg_temp.act(14, pg_temp.resending(141, '{}', null, 'x'), 1, 'resend 141');
  perform pg_temp.act(14, pg_temp.withdrawing(141), 1, 'withdraw 141');

  perform pg_temp.act(12, format('public.lock_year(%L, 2024)', pg_temp.id(61)), 1, 'lock');
  -- Everything is refused in the locked year.
  perform pg_temp.stored(14, 143, 1143);
  perform pg_temp.stored(11, 144, 1144);
  perform pg_temp.refused(14, pg_temp.submitting(143, 'patents/patent/filed'), 'year_locked', 'submit');
  perform pg_temp.refused(14, pg_temp.resending(122, '{}', null, 'x'), 'year_locked', 'resend');
  perform pg_temp.refused(14, pg_temp.withdrawing(142), 'year_locked', 'withdraw');
  perform pg_temp.refused(8, pg_temp.approving(142, 5), 'year_locked', 'approve');
  perform pg_temp.refused(8, pg_temp.rejecting(142), 'year_locked', 'reject');

  perform pg_temp.act(6, format('public.open_exception(%L, %L, ''x'')', pg_temp.id(61), pg_temp.id(14)), 1, 'open');
  perform pg_temp.act(8, pg_temp.approving(142, 5), 1, 'approve under the exception');
  perform pg_temp.refused(11, pg_temp.submitting(144, 'patents/patent/filed'), 'year_locked',
    'the exception is for C only, not for B');
  perform pg_temp.refused(2, pg_temp.approving(111, 10), 'year_locked', 'nor for the proctor of B');
  perform pg_temp.act(8, format('public.close_exception(%L, %L)', pg_temp.id(61), pg_temp.id(14)), 1, 'close');
  perform pg_temp.act(12, format('public.unlock_year(%L, 2024, ''x'')', pg_temp.id(61)), 1, 'unlock');
end $$;

rollback;
