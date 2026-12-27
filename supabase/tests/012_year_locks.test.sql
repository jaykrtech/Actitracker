-- Tests for 012_year_locks.sql. Run through run.sh. Fake data only. The checks
-- happen in one transaction that is rolled back, except the last part: two
-- sessions can only see each other's rows if they are committed.

-- ---------------------------------------------------------------
-- Helpers (temporary, the same as in the 011 test unless said otherwise)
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

-- A statement run directly (not as an app user) must be refused with this code.
create function pg_temp.blocked(statement text, want text, label text) returns void
language plpgsql as $$
declare
  got text := 'no error';
  state text;
  detail text;
begin
  begin
    execute statement;
  exception when others then
    get stacked diagnostics state = returned_sqlstate, detail = pg_exception_detail;
    got := case when state = 'P0001' then detail else state end;
  end;
  if got <> want then
    raise exception 'FAILED: % (wanted %, got %)', label, want, got;
  end if;
  raise notice 'ok - refused (%): %', want, label;
end $$;

create function pg_temp.locking(year integer, batch integer default 2024) returns text
language sql as $$ select format('public.lock_year(%L, %L)', pg_temp.id(year), batch) $$;

create function pg_temp.unlocking(year integer, batch integer default 2024, reason text default 'Fake reason') returns text
language sql as $$ select format('public.unlock_year(%L, %L, %L)', pg_temp.id(year), batch, reason) $$;

create function pg_temp.opening(year integer, student integer, reason text default 'Fake reason') returns text
language sql as $$ select format('public.open_exception(%L, %L, %L)', pg_temp.id(year), pg_temp.id(student), reason) $$;

create function pg_temp.closing(year integer, student integer) returns text
language sql as $$ select format('public.close_exception(%L, %L)', pg_temp.id(year), pg_temp.id(student)) $$;

create function pg_temp.asking(student integer, day text) returns text
language sql as $$ select format('to_jsonb(public.date_is_locked(%L, %L))', pg_temp.id(student), day) $$;

begin;

-- ---------------------------------------------------------------
-- The functions
-- ---------------------------------------------------------------
do $$
declare
  f regprocedure;
  r text;
  app regprocedure[] := array[
    'public.lock_year(uuid,integer)', 'public.unlock_year(uuid,integer,text)',
    'public.open_exception(uuid,uuid,text)', 'public.close_exception(uuid,uuid)',
    'public.date_is_locked(uuid,date)'];
  internal regprocedure[] := array[
    'public.acting_admin()', 'public.lock_batch(uuid,integer)', 'public.undecided_in_year(uuid,integer)',
    'public.guard_locked_academic_year()', 'public.guard_locked_admission_year()'];
begin
  foreach f in array app loop
    perform pg_temp.ok(
      (select p.prosecdef and p.proconfig = array['search_path=""']
              and not exists (select 1 from aclexplode(p.proacl) a where a.grantee = 0)
       from pg_proc p where p.oid = f),
      f || ' is security definer, has an empty search_path and is not public');
    perform pg_temp.ok(has_function_privilege('authenticated', f, 'EXECUTE'), 'authenticated can execute ' || f);
    foreach r in array array['anon', 'service_role'] loop
      perform pg_temp.ok(not has_function_privilege(r, f, 'EXECUTE'), r || ' cannot execute ' || f);
    end loop;
  end loop;
  foreach f in array internal loop
    foreach r in array array['anon', 'authenticated', 'service_role'] loop
      perform pg_temp.ok(not has_function_privilege(r, f, 'EXECUTE'), r || ' cannot execute the internal ' || f);
    end loop;
  end loop;
end $$;

-- ---------------------------------------------------------------
-- Fake people. The email of person n is person.n@example.com.
--   1  proctor of everybody        16  student, admission year 2022
--   6  admin                       17  student without submissions
--  10  student A                   18  student with submissions in 2024-25 only
--  11  student B
-- ---------------------------------------------------------------
insert into public.people (id, email, full_name, admission_year)
select pg_temp.id(n), format('person.%s@example.com', n), 'Person ' || n,
       case when n = 16 then 2022 when n >= 10 then 2024 end
from unnest(array[1, 6, 10, 11, 16, 17, 18]) n;
insert into public.user_roles (person_id, role)
select pg_temp.id(n), case n when 1 then 'proctor' when 6 then 'admin' else 'student' end
from unnest(array[1, 6, 10, 11, 16, 17, 18]) n;
insert into public.proctor_assignments (student_id, proctor_id)
select pg_temp.id(n), pg_temp.id(1) from unnest(array[10, 11, 16, 17, 18]) n;
insert into public.academic_years (id, label, starts_on, ends_on) values
  (pg_temp.id(61), '2024-25', '2024-10-01', '2025-09-30'),
  (pg_temp.id(62), '2025-26', '2025-10-01', '2026-08-31');

-- ---------------------------------------------------------------
-- Locking. A in 2025-26: 201 pending, 202 approved, 203 rejected, 204
-- withdrawn, 205 on hold (nss_clubs is full after 202). A in 2024-25: 206.
-- B: 207 in 2025-26. Undecided in 2025-26 for 2024: 201, 205 and 207.
-- ---------------------------------------------------------------
do $$
declare
  a jsonb;
  c record;
begin
  perform pg_temp.submit(10, 201, 'patents/patent/filed', '2025-11-01');
  perform pg_temp.submit(10, 202, 'nss_clubs/indec/once_year', '2025-11-02');
  perform pg_temp.submit(10, 203, 'patents/patent/filed', '2025-11-03');
  perform pg_temp.submit(10, 204, 'patents/patent/filed', '2025-11-04');
  perform pg_temp.call(1, pg_temp.approving(202, 20));
  perform pg_temp.submit(10, 205, 'nss_clubs/book_drive/coordinator', '2025-11-05');
  perform pg_temp.submit(10, 206, 'patents/patent/filed', '2025-03-01');
  perform pg_temp.submit(11, 207, 'patents/patent/filed', '2025-11-06');
  perform pg_temp.submit(16, 208, 'patents/patent/filed', '2025-11-07');
  perform pg_temp.submit(18, 209, 'patents/patent/filed', '2025-03-01');
  perform pg_temp.call(1, pg_temp.rejecting(203));
  perform pg_temp.call(10, pg_temp.withdrawing(204));
  perform pg_temp.ok(pg_temp.status(205) = 'on_hold', '205 is on hold');

  perform pg_temp.refused(6, pg_temp.unlocking(62), 'not_locked', 'unlocking a year that is not locked');
  perform pg_temp.refused(6, pg_temp.opening(62, 10), 'not_locked', 'an exception without a lock');
  perform pg_temp.refused(6, format('public.lock_year(%L, 2024)', pg_temp.id(99)), 'year_not_found', 'an unknown year');
  perform pg_temp.refused(6, pg_temp.locking(62, 1999), 'bad_admission_year', 'admission year 1999');
  perform pg_temp.refused(6, pg_temp.locking(62, null), 'bad_admission_year', 'no admission year');

  a := pg_temp.call(6, pg_temp.locking(62));
  perform pg_temp.ok(a ->> 'result' = 'ok' and (a ->> 'undecided')::int = 3, 'locking reports 3 undecided submissions');
  perform pg_temp.ok(
    (select count(*) = 1 and bool_and(locked_by = pg_temp.id(6) and id = (a ->> 'lock_id')::uuid)
     from public.year_locks where unlocked_at is null),
    'one lock is in force, by the admin');
  perform pg_temp.refused(6, pg_temp.locking(62), 'already_locked', 'locking it twice');

  -- Everything in the locked year is refused.
  perform pg_temp.stored(10, 210, 1210);
  perform pg_temp.refused(10, pg_temp.submitting(210, 'patents/patent/filed', '2025-11-08'), 'year_locked', 'submit');
  perform pg_temp.refused(10, pg_temp.resending(203, '{}', null, 'x'), 'year_locked', 'resend');
  perform pg_temp.refused(10, pg_temp.resending(203, '{"event_starts_at": "2025-03-01"}'), 'year_locked',
    'resend that moves the event out');
  for c in select unnest(array[201, 203, 205]) as s loop
    perform pg_temp.refused(10, pg_temp.withdrawing(c.s), 'year_locked', 'withdraw ' || c.s);
  end loop;
  perform pg_temp.refused(1, pg_temp.approving(201, 10), 'year_locked', 'approve');
  perform pg_temp.refused(1, pg_temp.approving(202, 19, 'x'), 'year_locked', 'change an approval');
  perform pg_temp.refused(1, pg_temp.rejecting(202), 'year_locked', 'reject an approval');
  perform pg_temp.refused(1, pg_temp.approving(203, 10), 'year_locked', 'approve a rejected one');

  -- The other year is open, but nothing can be moved into the locked one.
  perform pg_temp.call(1, pg_temp.rejecting(206));
  perform pg_temp.refused(10, pg_temp.resending(206, '{"event_starts_at": "2025-11-09"}'), 'year_locked',
    'resend that moves the event in');
  perform pg_temp.call(10, pg_temp.resending(206, '{}', null, 'x'));
  perform pg_temp.ok(pg_temp.status(206) = 'pending', 'the year that is not locked works');
  perform pg_temp.call(1, pg_temp.approving(208, 10));
  perform pg_temp.ok(pg_temp.status(208) = 'approved', 'so does another admission year');
end $$;

-- ---------------------------------------------------------------
-- A lock in force freezes the dates and the admission years
-- ---------------------------------------------------------------
do $$
begin
  perform pg_temp.blocked(format('update public.academic_years set starts_on = ''2025-10-02'' where id = %L', pg_temp.id(62)),
    'year_locked', 'the start of a locked year');
  perform pg_temp.blocked(format('update public.academic_years set ends_on = ''2026-09-30'' where id = %L', pg_temp.id(62)),
    'year_locked', 'the end of a locked year');
  update public.academic_years set label = '2025-2026', sem1_starts_on = '2025-10-01', sem1_ends_on = '2026-01-31'
    where id = pg_temp.id(62);
  perform pg_temp.ok(true, 'its label and semesters can change');
  perform pg_temp.blocked(format('delete from public.academic_years where id = %L', pg_temp.id(62)),
    '23503', 'deleting a locked year');
  -- 23P01: the years would overlap (005). This is why no new or changed year
  -- can take a submission out of a lock.
  perform pg_temp.blocked(
    'insert into public.academic_years (label, starts_on, ends_on) values (''Other'', ''2025-11-01'', ''2025-12-01'')',
    '23P01', 'a new year inside the locked one');
  perform pg_temp.blocked(format('update public.academic_years set ends_on = ''2025-10-15'' where id = %L', pg_temp.id(61)),
    '23P01', 'stretching the year before into the locked one');
  update public.academic_years set ends_on = '2025-09-29' where id = pg_temp.id(61);
  update public.academic_years set ends_on = '2025-09-30' where id = pg_temp.id(61);
  perform pg_temp.ok(true, 'a year without a lock can change');

  perform pg_temp.blocked(format('update public.people set admission_year = 2022 where id = %L', pg_temp.id(10)),
    'year_locked', 'moving A to another batch');
  perform pg_temp.blocked(format('update public.people set admission_year = null where id = %L', pg_temp.id(11)),
    'year_locked', 'taking the batch of B away');
  update public.people set section = 'B', admission_year = 2024 where id = pg_temp.id(10);
  perform pg_temp.ok(true, 'other changes to A are fine');
  update public.people set admission_year = 2022 where id in (pg_temp.id(17), pg_temp.id(18));
  update public.people set admission_year = 2024 where id in (pg_temp.id(17), pg_temp.id(18));
  update public.people set admission_year = 2023 where id = pg_temp.id(16);
  update public.people set admission_year = 2022 where id = pg_temp.id(16);
  perform pg_temp.ok(true, 'students without submissions in a locked year can move');
end $$;

-- ---------------------------------------------------------------
-- Asking, and exceptions
-- ---------------------------------------------------------------
do $$
declare
  c record;
begin
  -- 1 October 2025 is the first day of the locked year.
  for c in select * from (values (10, 10, '2025-09-30', false), (10, 10, '2025-10-01', true), (10, 10, '2026-08-31', true),
                                 (10, 10, '2026-09-01', false), (1, 10, '2025-11-01', true), (16, 16, '2025-11-01', false))
           v(person, student, day, locked) loop
    perform pg_temp.ok(pg_temp.call(c.person, pg_temp.asking(c.student, c.day)) = to_jsonb(c.locked),
      format('person %s asks about %s for %s: %s', c.person, c.day, c.student, c.locked));
  end loop;
  perform pg_temp.refused(11, pg_temp.asking(10, '2025-11-01'), 'student_not_found', 'B asks about A');
  perform pg_temp.refused(6, pg_temp.asking(10, '2025-11-01'), 'student_not_found', 'the admin asks');
  perform pg_temp.refused(10, pg_temp.asking(99, '2025-11-01'), 'student_not_found', 'an unknown student');
  perform pg_temp.refused(10, pg_temp.asking(10, null), 'bad_dates', 'no date');

  perform pg_temp.refused(6, pg_temp.opening(62, 10, '  '), 'reason_needed', 'an exception without a reason');
  perform pg_temp.refused(6, pg_temp.opening(62, 10, null), 'reason_needed', 'an exception with no reason at all');
  perform pg_temp.refused(6, pg_temp.opening(62, 99), 'student_not_found', 'an exception for nobody');
  perform pg_temp.refused(6, pg_temp.opening(62, 16), 'not_locked', 'an exception for a batch that is not locked');
  perform pg_temp.refused(6, pg_temp.opening(61, 10), 'not_locked', 'an exception for a year that is not locked');
  perform pg_temp.refused(6, pg_temp.closing(62, 10), 'no_exception', 'closing what is not open');

  perform pg_temp.call(6, pg_temp.opening(62, 10));
  perform pg_temp.refused(6, pg_temp.opening(62, 10), 'exception_open', 'opening it twice');
  perform pg_temp.ok(pg_temp.call(10, pg_temp.asking(10, '2025-11-01')) = 'false', 'with an exception A is not locked');
  perform pg_temp.ok(pg_temp.call(11, pg_temp.asking(11, '2025-11-01')) = 'true', 'B still is');
  perform pg_temp.call(10, pg_temp.submitting(210, 'patents/patent/filed', '2025-11-08'));
  perform pg_temp.call(10, pg_temp.resending(203, '{}', null, 'x'));
  perform pg_temp.call(1, pg_temp.approving(201, 10));
  perform pg_temp.call(1, pg_temp.rejecting(203));
  perform pg_temp.call(10, pg_temp.withdrawing(203));
  perform pg_temp.ok(pg_temp.status(210) = 'pending' and pg_temp.status(201) = 'approved'
    and pg_temp.status(203) = 'withdrawn', 'the exception allows all five');
  perform pg_temp.refused(1, pg_temp.approving(207, 10), 'year_locked', 'but not for B');

  perform pg_temp.call(6, pg_temp.closing(62, 10));
  perform pg_temp.ok(pg_temp.call(10, pg_temp.asking(10, '2025-11-01')) = 'true', 'closed again');
  perform pg_temp.refused(1, pg_temp.rejecting(201), 'year_locked', 'and refused again');
  perform pg_temp.refused(6, pg_temp.closing(62, 10), 'no_exception', 'closing it twice');

  perform pg_temp.refused(6, pg_temp.unlocking(62, 2024, ''), 'reason_needed', 'unlocking without a reason');
  perform pg_temp.refused(6, pg_temp.unlocking(62, 2024, null), 'reason_needed', 'unlocking with no reason at all');
  perform pg_temp.call(6, pg_temp.unlocking(62));
  perform pg_temp.ok(
    (select unlocked_by = pg_temp.id(6) and unlock_reason = 'Fake reason' and unlocked_at >= locked_at
     from public.year_locks),
    'unlocked, with the admin and the reason');
  perform pg_temp.ok(pg_temp.call(10, pg_temp.asking(10, '2025-11-01')) = 'false', 'the year is open');
  perform pg_temp.call(1, pg_temp.approving(207, 10));
  update public.people set admission_year = 2022 where id = pg_temp.id(11);
  update public.people set admission_year = 2024 where id = pg_temp.id(11);
  perform pg_temp.ok(true, 'and nothing is frozen any more');
end $$;

rollback;

-- ---------------------------------------------------------------
-- On hold after unlocking. B (11) and A (10) each have INDEC (20) in 2024-25
-- and a book drive (5) in 2025-26. Both are in nss_clubs, cap 20.
-- ---------------------------------------------------------------
begin;

insert into public.people (id, email, full_name, admission_year)
select pg_temp.id(n), format('person.%s@example.com', n), 'Person ' || n, case when n >= 10 then 2024 end
from unnest(array[1, 6, 10, 11]) n;
insert into public.user_roles (person_id, role)
select pg_temp.id(n), case n when 1 then 'proctor' when 6 then 'admin' else 'student' end
from unnest(array[1, 6, 10, 11]) n;
insert into public.proctor_assignments (student_id, proctor_id)
select pg_temp.id(n), pg_temp.id(1) from unnest(array[10, 11]) n;
insert into public.academic_years (id, label, starts_on, ends_on) values
  (pg_temp.id(61), '2024-25', '2024-10-01', '2025-09-30'),
  (pg_temp.id(62), '2025-26', '2025-10-01', '2026-08-31');

do $$
declare
  a jsonb;
  log_end bigint;
begin
  perform pg_temp.submit(11, 301, 'nss_clubs/indec/once_year', '2025-03-01');
  perform pg_temp.submit(11, 302, 'nss_clubs/book_drive/coordinator', '2025-11-01');
  perform pg_temp.submit(10, 311, 'nss_clubs/indec/once_year', '2025-03-01');
  perform pg_temp.submit(10, 312, 'nss_clubs/book_drive/coordinator', '2025-11-01');
  perform pg_temp.call(1, pg_temp.approving(301, 20));
  perform pg_temp.call(1, pg_temp.approving(311, 20));
  perform pg_temp.ok(pg_temp.status(302) = 'on_hold' and pg_temp.status(312) = 'on_hold', 'both book drives are on hold');

  perform pg_temp.call(6, pg_temp.locking(62));
  perform pg_temp.call(1, pg_temp.rejecting(301));
  perform pg_temp.call(1, pg_temp.rejecting(311));
  perform pg_temp.ok(pg_temp.status(302) = 'on_hold' and pg_temp.status(312) = 'on_hold', 'locked: nothing moves');

  select max(id) into log_end from public.audit_log;
  a := pg_temp.call(6, pg_temp.unlocking(62));
  perform pg_temp.ok(
    pg_temp.status(302) = 'pending' and pg_temp.status(312) = 'pending' and jsonb_array_length(a -> 'moved') = 2,
    'unlocking brings both back to pending');
  perform pg_temp.ok(
    (select count(*) = 3 and bool_and(actor_id = pg_temp.id(6)) from public.audit_log where id > log_end),
    'the log names the admin for the lock row and both submissions');

  perform pg_temp.call(6, pg_temp.locking(62));
  perform pg_temp.call(1, pg_temp.approving(301, 20));
  perform pg_temp.call(1, pg_temp.approving(311, 20));
  perform pg_temp.ok(pg_temp.status(302) = 'pending' and pg_temp.status(312) = 'pending', 'locked: nothing moves');

  a := pg_temp.call(6, pg_temp.opening(62, 11));
  perform pg_temp.ok(
    pg_temp.status(302) = 'on_hold' and pg_temp.status(312) = 'pending'
    and a -> 'moved' -> 0 ->> 'id' = pg_temp.id(302)::text and jsonb_array_length(a -> 'moved') = 1,
    'an exception puts B''s on hold, and leaves A''s alone');

  perform pg_temp.call(6, pg_temp.closing(62, 11));
  perform pg_temp.call(1, pg_temp.rejecting(301));
  perform pg_temp.ok(pg_temp.status(302) = 'on_hold', 'closed: it stays');
  a := pg_temp.call(6, pg_temp.opening(62, 11));
  perform pg_temp.ok(pg_temp.status(302) = 'pending' and jsonb_array_length(a -> 'moved') = 1,
    'opening again brings it back');
end $$;

rollback;

-- ---------------------------------------------------------------
-- Two sessions at the same moment. The rows are committed and removed at the
-- end. person 30: student, 31: their proctor, 32: admin
-- ---------------------------------------------------------------
create extension dblink;

-- A session that waits for the wrong thing fails instead of hanging.
set statement_timeout = '60s';

insert into public.people (id, email, full_name, admission_year)
  select pg_temp.id(n), format('person.%s@example.com', n), 'Person ' || n, case when n = 30 then 2024 end
  from unnest(array[30, 31, 32]) n;
insert into public.user_roles (person_id, role)
  values (pg_temp.id(30), 'student'), (pg_temp.id(31), 'proctor'), (pg_temp.id(32), 'admin');
insert into public.proctor_assignments (student_id, proctor_id) values (pg_temp.id(30), pg_temp.id(31));
insert into public.academic_years (id, label, starts_on, ends_on)
  values (pg_temp.id(63), 'Two sessions', '2024-10-01', '2025-09-30');
select pg_temp.stored(30, s, s + 1000) from generate_series(401, 403) s;
select pg_temp.call(30, pg_temp.submitting(401, 'patents/patent/filed'));
select pg_temp.call(30, pg_temp.submitting(402, 'patents/patent/filed'));

create function pg_temp.second_waits(statement text) returns void
language plpgsql as $$
declare
  pid integer := (select p from dblink('second', 'select pg_backend_pid()') as t(p integer));
begin
  perform dblink_send_query('second', statement);
  for i in 1 .. 100 loop
    if cardinality(pg_blocking_pids(pid)) > 0 then
      return;
    end if;
    perform pg_sleep(0.05);
  end loop;
  raise exception 'FAILED: the second session did not wait: %', statement;
end $$;

-- "first" does its call and stays open, "second" sends its call, "first"
-- commits. Returns the answer of "second", or {"error": code}.
create function pg_temp.race(first_call text, second_statement text) returns jsonb
language plpgsql as $$
declare
  answer jsonb;
  code text;
begin
  perform dblink_exec('first', 'begin');
  perform * from dblink('first', 'select (' || first_call || ')::text') as t(r text);
  perform pg_temp.second_waits(second_statement);
  perform dblink_exec('first', 'commit');
  begin
    select r::jsonb into answer from dblink_get_result('second') as t(r text);
  exception when others then
    get stacked diagnostics code = pg_exception_detail;
    answer := jsonb_build_object('error', code);
  end;
  perform * from dblink_get_result('second') as t(r text);
  return answer;
end $$;

create function pg_temp.open_as(name text, person integer) returns void
language plpgsql as $$
begin
  perform dblink_connect(name, 'host=127.0.0.1 user=postgres dbname=postgres');
  perform dblink_exec(name, format('set request.jwt.claims = %L', pg_temp.claims(person)));
  perform dblink_exec(name, 'set role authenticated');
end $$;

create function pg_temp.reopen(first_person integer, second_person integer) returns void
language plpgsql as $$
begin
  if 'first' = any (dblink_get_connections()) then
    perform dblink_disconnect('first');
    perform dblink_disconnect('second');
  end if;
  perform pg_temp.open_as('first', first_person);
  perform pg_temp.open_as('second', second_person);
end $$;

create function pg_temp.sql_of(call text) returns text
language sql as $$ select 'select (' || call || ')::text' $$;

do $$
declare
  a jsonb;
begin
  -- Unlocking between the cases is done on its own connection: done here it
  -- would keep the students locked until this whole block ends.
  perform pg_temp.open_as('admin', 32);

  -- The approval comes first: it is saved, and the lock comes after it.
  perform pg_temp.reopen(31, 32);
  a := pg_temp.race(pg_temp.approving(401, 10), pg_temp.sql_of(pg_temp.locking(63)));
  perform pg_temp.ok(
    a ->> 'result' = 'ok' and (a ->> 'undecided')::int = 1 and pg_temp.status(401) = 'approved',
    'locking waits for a running approval, which is saved first');
  perform * from dblink('admin', pg_temp.sql_of(pg_temp.unlocking(63))) as t(r text);

  -- The lock comes first: the approval is refused.
  perform pg_temp.reopen(32, 31);
  a := pg_temp.race(pg_temp.locking(63), pg_temp.sql_of(pg_temp.approving(402, 10)));
  perform pg_temp.ok(a = '{"error": "year_locked"}' and pg_temp.status(402) = 'pending',
    'an approval sent while locking waits and is refused');
  perform * from dblink('admin', pg_temp.sql_of(pg_temp.unlocking(63))) as t(r text);

  -- The same for a new submission.
  perform pg_temp.reopen(32, 30);
  a := pg_temp.race(pg_temp.locking(63), pg_temp.sql_of(pg_temp.submitting(403, 'patents/patent/filed')));
  perform pg_temp.ok(a = '{"error": "year_locked"}' and pg_temp.status(403) is null,
    'a submit sent while locking waits and is refused');
  perform * from dblink('admin', pg_temp.sql_of(pg_temp.unlocking(63))) as t(r text);

  -- A change of the dates while locking. The second session is the database
  -- owner, as in the SQL editor.
  perform pg_temp.reopen(32, 32);
  perform dblink_exec('second', 'reset role');
  a := pg_temp.race(pg_temp.locking(63),
    format('update public.academic_years set ends_on = ''2025-09-29'' where id = %L returning ''{}''::text', pg_temp.id(63)));
  perform pg_temp.ok(a = '{"error": "year_locked"}'
    and (select ends_on = '2025-09-30' from public.academic_years where id = pg_temp.id(63)),
    'a change of the dates sent while locking waits and is refused');

  perform dblink_disconnect('first');
  perform dblink_disconnect('second');
  perform dblink_disconnect('admin');
end $$;

reset statement_timeout;

begin;
set local session_replication_role = replica;
delete from public.audit_log where actor_id in (pg_temp.id(30), pg_temp.id(31), pg_temp.id(32));
delete from public.year_locks where academic_year_id = pg_temp.id(63);
delete from public.submission_files where submission_id in (
  select id from public.submissions where student_id = pg_temp.id(30));
delete from public.submissions where student_id = pg_temp.id(30);
delete from public.proctor_assignments where student_id = pg_temp.id(30);
delete from public.user_roles where person_id in (pg_temp.id(30), pg_temp.id(31), pg_temp.id(32));
delete from public.people where id in (pg_temp.id(30), pg_temp.id(31), pg_temp.id(32));
delete from public.academic_years where id = pg_temp.id(63);
delete from storage.objects where name like pg_temp.id(30) || '/%';
commit;

do $$ begin
  perform pg_temp.ok(
    not exists (select 1 from public.people) and not exists (select 1 from public.submissions)
    and not exists (select 1 from public.year_locks) and not exists (select 1 from public.academic_years)
    and not exists (select 1 from storage.objects),
    'the two-session rows are removed');
end $$;

drop extension dblink;
