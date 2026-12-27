-- Tests for 011_decisions.sql. Run through run.sh. Fake data only. The checks
-- happen in one transaction that is rolled back, except the last part: two
-- sessions can only see each other's rows if they are committed.
--
-- Expected points are worked out by hand from docs/RULES.md.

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

-- The newest log row of a submission.
create function pg_temp.last_actor(submission integer) returns uuid
language sql as $$
  select actor_id from public.audit_log
  where table_name = 'submissions' and row_id = pg_temp.id(submission) order by id desc limit 1;
$$;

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

begin;

-- ---------------------------------------------------------------
-- The functions
-- ---------------------------------------------------------------
do $$
declare
  f regprocedure;
  r text;
  app regprocedure[] := array[
    'public.submit_submission(uuid,text,text,text,text,timestamptz,jsonb,date,numeric,numeric,uuid)',
    'public.resend_submission(uuid,integer,text,text,text,text,timestamptz,date,numeric,numeric,uuid,jsonb,text)',
    'public.withdraw_submission(uuid,integer)', 'public.preview_approval(uuid,numeric)',
    'public.approve_submission(uuid,integer,numeric,text)', 'public.reject_submission(uuid,integer,text,text)'];
  internal regprocedure[] := array[
    'public.refuse(text)', 'public.lock_student(uuid)', 'public.year_is_locked(uuid,date)',
    'public.acting_student()',
    'public.check_submission_details(uuid,uuid,text,text,text,text,timestamptz,date,numeric,numeric,uuid)',
    'public.read_submission_files(uuid,uuid,jsonb)', 'public.hold_changes(integer,uuid,public.submissions[])',
    'public.reconcile_on_hold(uuid)', 'public.lock_for_decision(uuid)',
    'public.check_award(public.submissions,numeric)'];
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

  perform pg_temp.ok(
    (select count(*) = 6 from pg_proc p
     where p.oid = any (app) and not ('p_person_id' = any (p.proargnames) or 'p_student_id' = any (p.proargnames))),
    'no function takes the person from the app');
end $$;

-- ---------------------------------------------------------------
-- Fake people. The email of person n is person.n@example.com.
--   1  proctor of A, of 9 and of D    9  student who is also a proctor
--   2  proctor of B                  10  student A
--   3  former proctor of A           11  student B
--   4  proctor without students      13  student D, deactivated
--   5  no role                       14  student C
--   6  admin                         15  student without a proctor
--   8  proctor of C, 16, 17; admin   16  student, admission year 2022
--  90  signed in, not in people      17  student, admission year 2021
-- ---------------------------------------------------------------
insert into public.people (id, email, full_name, admission_year, active)
select pg_temp.id(n), format('person.%s@example.com', n), 'Person ' || n,
       case n when 16 then 2022 when 17 then 2021 else case when n >= 9 then 2024 end end, n <> 13
from unnest(array[1, 2, 3, 4, 5, 6, 8, 9, 10, 11, 13, 14, 15, 16, 17]) n;

insert into public.user_roles (person_id, role)
select pg_temp.id(n), role
from (values (1, 'proctor'), (2, 'proctor'), (3, 'proctor'), (4, 'proctor'), (6, 'admin'),
             (8, 'proctor'), (8, 'admin'), (9, 'proctor'), (9, 'student'), (10, 'student'), (11, 'student'),
             (13, 'student'), (14, 'student'), (15, 'student'), (16, 'student'), (17, 'student')) v(n, role);

insert into public.proctor_assignments (student_id, proctor_id, starts_at, ends_at)
select pg_temp.id(s), pg_temp.id(p), '2025-01-01', e::timestamptz
from (values (10, 3, '2025-02-01'), (10, 1, null), (9, 1, null), (13, 1, null), (11, 2, null),
             (14, 8, null), (16, 8, null), (17, 8, null)) v(s, p, e);

insert into public.academic_years (id, label, starts_on, ends_on) values
  (pg_temp.id(61), '2024-25', '2024-10-01', '2025-09-30'),
  (pg_temp.id(62), '2025-26', '2025-10-01', '2026-08-31');

-- ---------------------------------------------------------------
-- Submitting
-- ---------------------------------------------------------------
do $$
declare
  a jsonb;
  s public.submissions;
begin
  perform pg_temp.stored(10, 101, 1101);
  a := pg_temp.call(10, pg_temp.submitting(101, 'nss_clubs/blood_donation/once_semester'));
  s := pg_temp.row_of(101);
  -- Version 1 for the row, one more for its file.
  perform pg_temp.ok(
    a ->> 'result' = 'ok' and s.status = 'pending' and s.student_id = pg_temp.id(10) and s.version = 2
    and s.reviewer_id is null and s.awarded_points is null and (a -> 'submission' ->> 'version')::int = 2,
    'A submits and it is pending');
  perform pg_temp.ok(
    (select count(*) = 1 and bool_and(f.kind = 'certificate' and f.size_bytes = 1000 and f.mime_type = 'application/pdf'
        and f.storage_path = concat_ws('/', pg_temp.id(10), pg_temp.id(101), pg_temp.id(1101)))
     from public.submission_files f where f.submission_id = pg_temp.id(101)),
    'with size, type and path taken from storage');
  perform pg_temp.ok(pg_temp.last_actor(101) = pg_temp.id(10), 'and the log names A');

  -- The same id again, also with other details: nothing is added.
  a := pg_temp.call(10, pg_temp.submitting(101, 'patents/patent/granted'));
  perform pg_temp.ok(
    a ->> 'result' = 'already_saved' and a -> 'submission' ->> 'criteria_id' = 'once_semester'
    and pg_temp.v(101) = 2 and (select count(*) = 1 from public.submission_files where submission_id = pg_temp.id(101)),
    'sending the same id again returns the saved submission and adds nothing');

  perform pg_temp.refused(11, pg_temp.submitting(101, 'patents/patent/filed'), 'id_not_usable',
    'B sends the id of a submission of A');

  -- A student without a proctor.
  a := pg_temp.submit(15, 150, 'patents/patent/filed');
  perform pg_temp.ok(a ->> 'result' = 'ok' and pg_temp.status(150) = 'pending', 'a student without a proctor can submit');
end $$;

do $$
declare
  ok_rule constant text := 'nss_clubs/blood_donation/once_semester';
  c record;
begin
  -- Every case uses submission 190, whose certificate is stored.
  perform pg_temp.stored(10, 190, 1190);
  for c in select * from (values
    (ok_rule, '2999-01-01 10:00+05:30', '', 'event_in_future', 'an event in the future'),
    (ok_rule, '2025-01-10 10:00+05:30', ', p_event_ends_on => ''2999-01-01''', 'event_in_future', 'an end date in the future'),
    (ok_rule, '2025-01-10 10:00+05:30', ', p_event_ends_on => ''2025-01-09''', 'bad_dates', 'an end before the start'),
    (ok_rule, 'infinity', '', 'bad_dates', 'an infinite start'),
    (ok_rule, '2023-05-01 10:00+05:30', '', 'outside_academic_years', 'an event outside every academic year'),
    -- 1 October 2024 in India starts at 30 September 18:30 UTC.
    (ok_rule, '2024-09-30 18:00+00', '', 'outside_academic_years', 'just before the first year, India time'),
    ('nss_clubs/blood_donation/nope', '2025-01-10', '', 'rule_not_active', 'an unknown criteria'),
    (ok_rule, '2025-01-10', ', p_units => 2', 'bad_units', 'units on a fixed criteria'),
    ('health/walkathon/per_day', '2025-01-10', '', 'bad_units', 'no units on a per-unit criteria'),
    ('health/walkathon/per_day', '2025-01-10', ', p_units => 1.5', 'bad_units', 'half a day'),
    ('health/walkathon/per_day', '2025-01-10', ', p_units => ''NaN''', 'bad_units', 'units that are not a number'),
    -- 999 rupees are 0.0999 points, rounded down to 0.0.
    ('sponsorship/sponsorship/per_rupee', '2025-01-10', ', p_units => 999', 'no_points_possible', 'a ceiling of 0'),
    (ok_rule, '2025-01-10', ', p_claimed_points => -1', 'bad_claimed_points', 'a negative claim'),
    (ok_rule, '2025-01-10', ', p_claimed_points => 1.25', 'bad_claimed_points', 'a claim with two decimals'),
    (ok_rule, '2025-01-10', format(', p_supersedes_id => %L', pg_temp.id(101)), 'bad_supersedes', 'a stage link without stages'),
    ('patents/patent/granted', '2025-01-10', format(', p_supersedes_id => %L', pg_temp.id(150)), 'bad_supersedes',
      'a stage link to another student''s submission')
  ) v(rule, starts, extra, code, label) loop
    perform pg_temp.refused(10, pg_temp.submitting(190, c.rule, c.starts, null, c.extra), c.code, c.label);
  end loop;

  perform pg_temp.refused(10, format('public.submit_submission(%L, %L, %L, %L, %L, %L, %L)', pg_temp.id(190),
    'nss_clubs', 'blood_donation', 'once_semester', '  ', '2025-01-10', jsonb_build_array(pg_temp.file(1190))),
    'bad_event_name', 'a blank event name');

  foreach c in array array[row(5), row(6), row(1), row(90), row(0), row(13)] loop
    perform pg_temp.refused(c.f1, pg_temp.submitting(190, ok_rule), 'not_allowed',
      format('person %s, who is not an active student, submits', c.f1));
  end loop;
end $$;

-- ---------------------------------------------------------------
-- Files
-- ---------------------------------------------------------------
do $$
declare
  rule constant text := 'nss_clubs/indec/once_year';
  five jsonb;
  c record;
begin
  perform pg_temp.stored(10, 191, 2001);
  perform pg_temp.stored(10, 191, 2002, '{"mimetype": "image/png"}');
  perform pg_temp.stored(10, 191, 2003, '{"size": 1000}');
  perform pg_temp.stored(10, 191, 2004, null);
  perform pg_temp.stored(10, 191, 2005, '{"size": 2097153, "mimetype": "image/png"}');
  perform pg_temp.stored(10, 191, 2006, '{"size": 0, "mimetype": "image/png"}');
  perform pg_temp.stored(10, 191, 2007, '{"size": 10, "mimetype": "text/html"}');
  perform pg_temp.stored(10, 191, 2008, '{"size": "10", "mimetype": "image/png"}');
  perform pg_temp.stored(11, 191, 2009);
  perform pg_temp.stored(10, 191, n) from generate_series(2011, 2017) n;

  perform pg_temp.refused(10, pg_temp.submitting(191, rule, '2025-01-10', '[]'), 'certificate_needed', 'no file at all');
  perform pg_temp.refused(10, pg_temp.submitting(191, rule, '2025-01-10', jsonb_build_array(pg_temp.file(2001, 'photo'))),
    'certificate_needed', 'a photo only');
  perform pg_temp.refused(10, pg_temp.submitting(191, rule, '2025-01-10',
    jsonb_build_array(pg_temp.file(2001), pg_temp.file(2011))), 'certificate_needed', 'two certificates');

  select jsonb_build_array(pg_temp.file(2001)) || jsonb_agg(pg_temp.file(n, 'photo')) into five
  from generate_series(2011, 2015) n;
  perform pg_temp.refused(10, pg_temp.submitting(191, rule, '2025-01-10', five || pg_temp.file(2016, 'other')),
    'too_many_files', 'a certificate and six others');
  perform pg_temp.refused(10, pg_temp.submitting(191, rule, '2025-01-10',
    jsonb_build_array(pg_temp.file(2001), pg_temp.file(2001, 'photo'))), 'bad_files', 'one file twice');
  perform pg_temp.refused(10, pg_temp.submitting(191, rule, '2025-01-10', '{}'), 'bad_files', 'not a list');
  perform pg_temp.refused(10, pg_temp.submitting(191, rule, '2025-01-10', '[{"id": "x", "kind": "certificate"}]'),
    'bad_files', 'an id that is not a uuid');
  perform pg_temp.refused(10, pg_temp.submitting(191, rule, '2025-01-10', jsonb_build_array(pg_temp.file(2001, 'video'))),
    'bad_files', 'an unknown kind');

  perform pg_temp.refused(10, pg_temp.submitting(191, rule, '2025-01-10', jsonb_build_array(pg_temp.file(2099))),
    'file_missing', 'a file that was never uploaded');
  perform pg_temp.refused(10, pg_temp.submitting(191, rule, '2025-01-10', jsonb_build_array(pg_temp.file(2009))),
    'file_missing', 'a file in the folder of B');
  for c in select * from (values (2002, 'no size'), (2003, 'no type'), (2004, 'no metadata'), (2005, 'over 2 MB'),
                                 (2006, 'empty'), (2007, 'an HTML file'), (2008, 'a size that is text')) v(n, label) loop
    perform pg_temp.refused(10, pg_temp.submitting(191, rule, '2025-01-10', jsonb_build_array(pg_temp.file(c.n))),
      'file_invalid', c.label);
  end loop;

  -- Size and type sent by the app are ignored.
  perform pg_temp.call(10, pg_temp.submitting(191, rule, '2025-01-10',
    jsonb_set(five, '{0}', pg_temp.file(2001) || '{"size": 5, "mime_type": "image/png"}')));
  perform pg_temp.ok(
    (select count(*) = 6 and bool_and(size_bytes = 1000 and mime_type = 'application/pdf')
     from public.submission_files where submission_id = pg_temp.id(191)),
    'a certificate and five others are saved, with size and type from storage');
  perform pg_temp.call(10, pg_temp.withdrawing(191));
end $$;

-- ---------------------------------------------------------------
-- Deciding: permission
-- 101 is a pending submission of A.
-- ---------------------------------------------------------------
do $$
declare
  n integer;
  want text;
  call text;
begin
  foreach n in array array[2, 3, 4, 5, 6, 8, 10, 11, 90, 0] loop
    want := case when n in (2, 3, 4, 8) then 'submission_not_found' else 'not_allowed' end;
    foreach call in array array[
      pg_temp.approving(101, 10), pg_temp.rejecting(101),
      format('public.preview_approval(%L, 10)', pg_temp.id(101))
    ] loop
      perform pg_temp.refused(n, call, want, format('person %s decides for A: %s', n, split_part(call, '(', 1)));
    end loop;
  end loop;
  perform pg_temp.refused(2, pg_temp.approving(199, 10), 'submission_not_found',
    'an unknown id gets the same answer');

  -- Person 9 is a student and a proctor.
  perform pg_temp.submit(9, 109, 'patents/patent/filed');
  perform pg_temp.refused(9, pg_temp.approving(109, 10), 'own_submission', 'approving their own submission');
  perform pg_temp.refused(9, pg_temp.rejecting(109), 'own_submission', 'rejecting their own submission');
  perform pg_temp.refused(9, format('public.preview_approval(%L, 10)', pg_temp.id(109)), 'own_submission',
    'previewing their own submission');

  -- Students: somebody else's and an unknown id look the same.
  perform pg_temp.refused(11, pg_temp.withdrawing(101), 'submission_not_found', 'B withdraws a submission of A');
  perform pg_temp.refused(11, format('public.withdraw_submission(%L, 1)', pg_temp.id(199)), 'submission_not_found',
    'B withdraws an unknown id');
  perform pg_temp.refused(11, pg_temp.resending(101, '{"event_name": "x"}'), 'submission_not_found', 'B resends for A');
  perform pg_temp.refused(1, pg_temp.withdrawing(101), 'not_allowed', 'the proctor withdraws');
  perform pg_temp.refused(10, 'public.reconcile_on_hold(null)::jsonb', '42501', 'a student calls the internal step');
end $$;

-- ---------------------------------------------------------------
-- Points, notes, conflicts and reasons
-- ---------------------------------------------------------------
do $$
declare
  a jsonb;
  s public.submissions;
  c record;
begin
  -- 101: blood donation once a semester, ceiling 10, step 1.
  for c in select * from (values (0::numeric, 'bad_points'), (-1, 'bad_points'), (10.5, 'bad_points'),
                                 (null, 'bad_points'), ('NaN'::numeric, 'bad_points'),
                                 (11, 'points_above_ceiling'), (8, 'note_needed')) v(points, code) loop
    perform pg_temp.refused(1, pg_temp.approving(101, c.points), c.code, format('101 approved with %s', c.points));
  end loop;
  perform pg_temp.refused(1, pg_temp.approving(101, 8, '   '), 'note_needed', 'a blank note is no note');

  a := pg_temp.call(1, pg_temp.approving(101, 10, null, 1));
  perform pg_temp.ok(a = jsonb_build_object('result', 'conflict', 'status', 'pending', 'version', 2)
    and pg_temp.status(101) = 'pending', 'approving an old version is a conflict and changes nothing');
  a := pg_temp.call(1, pg_temp.rejecting(101, 'wrong_certificate', null, 1));
  perform pg_temp.ok(a ->> 'result' = 'conflict' and pg_temp.status(101) = 'pending', 'so is rejecting it');
  a := pg_temp.call(10, pg_temp.withdrawing(101, 1));
  perform pg_temp.ok(a ->> 'result' = 'conflict' and pg_temp.status(101) = 'pending', 'and withdrawing it');

  a := pg_temp.call(1, pg_temp.approving(101, 8, 'Fake reason'));
  s := pg_temp.row_of(101);
  perform pg_temp.ok(
    a ->> 'result' = 'ok' and s.status = 'approved' and s.awarded_points = 8 and s.reviewer_id = pg_temp.id(1)
    and s.reviewed_at is not null and s.decision_note = 'Fake reason' and s.version = 3,
    'approved below the ceiling with a note');
  perform pg_temp.ok(pg_temp.last_actor(101) = pg_temp.id(1), 'and the log names the proctor');

  -- Changing the decision.
  perform pg_temp.refused(1, pg_temp.approving(101, 7), 'note_needed', 'lowering an approval without a note');
  perform pg_temp.call(1, pg_temp.approving(101, 10));
  perform pg_temp.ok((pg_temp.row_of(101)).awarded_points = 10, 'raised to the ceiling without a note');
  perform pg_temp.refused(10, pg_temp.withdrawing(101), 'status_not_allowed', 'withdrawing an approved one');
  perform pg_temp.refused(10, pg_temp.resending(101, '{}', null, 'note'), 'status_not_allowed', 'resending an approved one');

  -- A judged activity (assessed, ceiling 20): no note below the ceiling, but
  -- a note to take points away.
  perform pg_temp.submit(11, 111, 'nss_clubs/other_club_activity/certified');
  perform pg_temp.call(2, pg_temp.approving(111, 12));
  perform pg_temp.ok((pg_temp.row_of(111)).awarded_points = 12, 'a judged activity below 20 needs no note');
  perform pg_temp.refused(2, pg_temp.approving(111, 11), 'note_needed', 'taking a point away needs one');
  perform pg_temp.refused(2, pg_temp.approving(111, 21), 'points_above_ceiling', 'above the category maximum');

  -- Rejecting.
  perform pg_temp.refused(2, pg_temp.rejecting(111, 'no_such_reason'), 'bad_reason', 'an unknown reason');
  perform pg_temp.refused(2, pg_temp.rejecting(111, null), 'bad_reason', 'no reason');
  perform pg_temp.refused(2, pg_temp.rejecting(111, 'other'), 'note_needed', '"other" without a note');
  update public.rejection_reasons set active = false where code = 'unreadable';
  perform pg_temp.refused(2, pg_temp.rejecting(111, 'unreadable'), 'bad_reason', 'a reason that is switched off');
  a := pg_temp.call(2, pg_temp.rejecting(111, 'other', 'Fake reason'));
  s := pg_temp.row_of(111);
  perform pg_temp.ok(
    a ->> 'result' = 'ok' and s.status = 'rejected' and s.rejection_reason = 'other' and s.awarded_points is null
    and s.reviewer_id = pg_temp.id(2), 'an approval is turned into a rejection');
  perform pg_temp.refused(2, pg_temp.rejecting(111), 'status_not_allowed', 'rejecting a rejected one');
  perform pg_temp.call(2, pg_temp.approving(111, 12));
  perform pg_temp.ok((pg_temp.row_of(111)).rejection_reason is null and pg_temp.status(111) = 'approved',
    'and back to approved');

  -- Per unit: walkathon, 2 per day, 12 days are 24.
  perform pg_temp.submit(11, 112, 'health/walkathon/per_day', '2025-01-10', ', p_units => 12');
  perform pg_temp.refused(2, pg_temp.approving(112, 25), 'points_above_ceiling', '25 points for 12 days');
  perform pg_temp.refused(2, pg_temp.approving(112, 23), 'note_needed', '23 points for 12 days without a note');
  perform pg_temp.call(2, pg_temp.approving(112, 24));
  perform pg_temp.ok((pg_temp.row_of(112)).awarded_points = 24, '24 points for 12 days');

  -- Sponsorship, step 0.1: 38,999 rupees are 3.8.
  perform pg_temp.submit(11, 113, 'sponsorship/sponsorship/per_rupee', '2025-01-10', ', p_units => 38999');
  perform pg_temp.refused(2, pg_temp.approving(113, 3.75, 'x'), 'bad_points', 'not a multiple of 0.1');
  perform pg_temp.refused(2, pg_temp.approving(113, 3.9), 'points_above_ceiling', '3.9 for 38,999 rupees');
  perform pg_temp.call(2, pg_temp.approving(113, 3.8));
  perform pg_temp.ok((pg_temp.row_of(113)).awarded_points = 3.8, '3.8 for 38,999 rupees');

  -- No current certificate.
  insert into public.submissions (id, student_id, category_id, activity_id, criteria_id, event_name, event_starts_at)
    values (pg_temp.id(114), pg_temp.id(11), 'patents', 'patent', 'filed', 'No file', '2025-01-10');
  perform pg_temp.refused(2, pg_temp.approving(114, 10), 'no_certificate', 'approving without a certificate');
  perform pg_temp.refused(2, format('public.preview_approval(%L, 10)', pg_temp.id(114)), 'no_certificate',
    'previewing without a certificate');

  perform pg_temp.call(11, pg_temp.withdrawing(114));
  perform pg_temp.refused(2, pg_temp.approving(114, 10), 'status_not_allowed', 'approving a withdrawn one');
  perform pg_temp.refused(11, pg_temp.withdrawing(114), 'status_not_allowed', 'withdrawing it twice');
end $$;

-- ---------------------------------------------------------------
-- award_mode "fixed", and a criteria retired later
-- ---------------------------------------------------------------
do $$
begin
  perform pg_temp.copy_v1(2);
  update public.rule_criteria set award_mode = 'fixed'
    where rule_set_version = 2 and category_id = 'nss_clubs' and activity_id = 'blood_donation' and id = 'once_semester';
  update public.rule_sets set status = 'published', published_at = now() where version = 2;
  insert into public.rule_assignments (admission_year, rule_set_version) values (2022, 2);

  perform pg_temp.submit(16, 160, 'nss_clubs/blood_donation/once_semester');
  perform pg_temp.refused(8, pg_temp.approving(160, 9, 'x'), 'points_fixed', 'less than a fixed figure');
  perform pg_temp.call(8, pg_temp.approving(160, 10));
  perform pg_temp.ok((pg_temp.row_of(160)).awarded_points = 10, 'exactly the fixed figure');

  perform pg_temp.submit(17, 170, 'patents/patent/filed');
  perform pg_temp.submit(17, 171, 'patents/patent/filed');
  perform pg_temp.call(8, pg_temp.rejecting(171));
  perform pg_temp.copy_v1(3);
  update public.rule_criteria set retired = true
    where rule_set_version = 3 and category_id = 'patents' and id = 'filed';
  update public.rule_sets set status = 'published', published_at = now() where version = 3;
  insert into public.rule_assignments (admission_year, rule_set_version) values (2021, 3);

  perform pg_temp.stored(17, 172, 1172);
  perform pg_temp.refused(17, pg_temp.submitting(172, 'patents/patent/filed'), 'rule_not_active', 'submitting a retired criteria');
  perform pg_temp.refused(17, pg_temp.resending(171, '{}', null, 'note'), 'rule_not_active', 'resending a retired criteria');
  perform pg_temp.call(8, pg_temp.approving(170, 10));
  perform pg_temp.ok(pg_temp.status(170) = 'approved', 'a retired criteria can still be decided');
end $$;

-- ---------------------------------------------------------------
-- On hold. Student 15 gets a proctor. nss_clubs has a cap of 20.
--   121 blood donation 10, 122 INDEC 20, 123 book drive 5.
-- ---------------------------------------------------------------
insert into public.proctor_assignments (student_id, proctor_id) values (pg_temp.id(15), pg_temp.id(4));

do $$
declare
  a jsonb;
  before text;
begin
  perform pg_temp.submit(15, 121, 'nss_clubs/blood_donation/once_semester', '2025-01-10');
  perform pg_temp.submit(15, 122, 'nss_clubs/indec/once_year', '2025-01-11');
  perform pg_temp.submit(15, 123, 'nss_clubs/book_drive/coordinator', '2025-01-12');

  a := pg_temp.call(4, pg_temp.approving(121, 10));
  perform pg_temp.ok(a -> 'moved' = '[]' and pg_temp.status(123) = 'pending', '10 of 20 used: nothing moves');

  before := pg_temp.fingerprint();
  a := pg_temp.call(4, format('public.preview_approval(%L, 20)', pg_temp.id(122)));
  perform pg_temp.ok(
    a = jsonb_build_object('result', 'ok', 'version', 2, 'total', 10, 'new_total', 20,
      'would_hold', jsonb_build_array(pg_temp.id(123)), 'would_return', '[]'::jsonb),
    'the preview gives the new total and what would go on hold');
  perform pg_temp.ok(pg_temp.fingerprint() = before, 'and changes nothing');

  a := pg_temp.call(4, pg_temp.approving(122, 20));
  perform pg_temp.ok(
    a -> 'moved' = jsonb_build_array(jsonb_build_object('id', pg_temp.id(123), 'status', 'on_hold', 'version', 3))
    and (pg_temp.row_of(123)).decision_note is not null,
    'the category is full: 123 goes on hold with a note');
  perform pg_temp.ok(pg_temp.last_actor(123) = pg_temp.id(4), 'and the log names the proctor who caused it');
  perform pg_temp.refused(4, pg_temp.approving(123, 5), 'status_not_allowed', 'approving a submission on hold');
  perform pg_temp.refused(4, pg_temp.rejecting(123), 'status_not_allowed', 'rejecting a submission on hold');

  a := pg_temp.submit(15, 124, 'nss_clubs/book_drive/coordinator', '2025-01-13');
  perform pg_temp.ok(a -> 'submission' ->> 'status' = 'on_hold' and pg_temp.v(124) = 2
    and (pg_temp.row_of(124)).decision_note is not null, 'a new one for a full category starts on hold');

  -- The approval of 122 is turned into a rejection: 10 of 20 again.
  a := pg_temp.call(4, pg_temp.rejecting(122));
  perform pg_temp.ok(
    pg_temp.status(123) = 'pending' and pg_temp.status(124) = 'pending'
    and (pg_temp.row_of(123)).decision_note is null and jsonb_array_length(a -> 'moved') = 2,
    'after the rejection both come back to pending');

  perform pg_temp.call(4, pg_temp.approving(122, 20));
  perform pg_temp.ok(pg_temp.status(123) = 'on_hold' and pg_temp.status(124) = 'on_hold', 'and go on hold again');
  -- 10 + 10 is still 20.
  a := pg_temp.call(4, pg_temp.approving(122, 10, 'x'));
  perform pg_temp.ok(a -> 'moved' = '[]' and pg_temp.status(123) = 'on_hold', 'lowered to 10: still full');
  a := pg_temp.call(4, format('public.preview_approval(%L, 5)', pg_temp.id(122)));
  perform pg_temp.ok(jsonb_array_length(a -> 'would_return') = 2, 'the preview shows what would come back');
  -- 10 + 5 leaves 5.
  a := pg_temp.call(4, pg_temp.approving(122, 5, 'x'));
  perform pg_temp.ok(pg_temp.status(123) = 'pending' and pg_temp.status(124) = 'pending',
    'lowered to 5: they come back');

  -- A lower stage of work that is already approved gains nothing, but no cap
  -- is the reason.
  perform pg_temp.submit(15, 125, 'qualifying_exams/exam/qualified');
  perform pg_temp.call(4, pg_temp.approving(125, 10));
  a := pg_temp.submit(15, 126, 'qualifying_exams/exam/appeared', '2025-01-10',
                      format(', p_supersedes_id => %L', pg_temp.id(125)));
  perform pg_temp.ok(a -> 'submission' ->> 'status' = 'pending', 'a lower stage is not put on hold');

  perform pg_temp.call(15, pg_temp.withdrawing(123));
  perform pg_temp.ok(pg_temp.status(123) = 'withdrawn' and pg_temp.last_actor(123) = pg_temp.id(15),
    'the student withdraws, and the log names them');
end $$;

-- ---------------------------------------------------------------
-- Resending. 111 of B is approved; reject it again and send it back.
-- ---------------------------------------------------------------
do $$
declare
  a jsonb;
  s public.submissions;
  v integer;
begin
  perform pg_temp.call(2, pg_temp.rejecting(111, 'other', 'Fake reason'));
  v := pg_temp.v(111);

  perform pg_temp.refused(11, pg_temp.resending(111), 'nothing_changed', 'nothing changed and no note');
  perform pg_temp.refused(11, pg_temp.resending(111, '{}', null, '  '), 'nothing_changed', 'a blank note');
  perform pg_temp.refused(11, pg_temp.resending(111, '{}', jsonb_build_array(jsonb_build_object('id', pg_temp.id(1111)))),
    'nothing_changed', 'the same file list');
  a := pg_temp.call(11, pg_temp.resending(111, '{}', null, 'x', v - 1));
  perform pg_temp.ok(a ->> 'result' = 'conflict' and a ->> 'status' = 'rejected' and pg_temp.v(111) = v,
    'resending an old version is a conflict');

  a := pg_temp.call(11, pg_temp.resending(111, '{}', null, 'Please look again'));
  s := pg_temp.row_of(111);
  perform pg_temp.ok(
    a ->> 'result' = 'ok' and s.status = 'pending' and s.student_note = 'Please look again' and s.version = v + 1
    and s.rejection_reason is null and s.reviewer_id is null and s.reviewed_at is null and s.decision_note is null,
    'a note alone is enough, and the old decision is cleared');
  perform pg_temp.ok(
    exists (select 1 from public.audit_log l
            where l.row_id = pg_temp.id(111) and l.actor_id = pg_temp.id(11)
              and l.old_row ->> 'rejection_reason' = 'other' and l.old_row ->> 'decision_note' = 'Fake reason'),
    'the log keeps the old decision and names the student');

  perform pg_temp.call(2, pg_temp.rejecting(111));
  v := pg_temp.v(111);
  perform pg_temp.stored(11, 111, 2101);
  perform pg_temp.stored(11, 111, 2102, '{"size": 500, "mimetype": "image/png"}');

  perform pg_temp.refused(11, pg_temp.resending(111, '{}', jsonb_build_array(pg_temp.file(2102, 'photo'))),
    'certificate_needed', 'removing the certificate');
  perform pg_temp.refused(11, pg_temp.resending(111, '{}',
    jsonb_build_array(jsonb_build_object('id', pg_temp.id(1111), 'kind', 'photo'), pg_temp.file(2101))),
    'bad_files', 'changing the kind of a kept file');
  perform pg_temp.refused(11, pg_temp.resending(111, '{}', jsonb_build_array(pg_temp.file(1112))),
    'file_already_used', 'a file of another submission');

  -- The row, the old file and the new file: three versions.
  perform pg_temp.call(11, pg_temp.resending(111, '{}', jsonb_build_array(pg_temp.file(2101))));
  perform pg_temp.ok(
    pg_temp.status(111) = 'pending' and pg_temp.v(111) = v + 3 and (pg_temp.row_of(111)).student_note is null
    and (select array_agg(id order by id) = array[pg_temp.id(2101)] from public.submission_files
         where submission_id = pg_temp.id(111) and replaced_at is null),
    'a new certificate replaces the old one, and the old note is gone');

  perform pg_temp.call(2, pg_temp.rejecting(111));
  perform pg_temp.refused(11, pg_temp.resending(111, '{}', jsonb_build_array(pg_temp.file(1111))),
    'file_already_used', 'bringing a replaced file back');
  perform pg_temp.call(11, pg_temp.resending(111, '{}',
    jsonb_build_array(jsonb_build_object('id', pg_temp.id(2101)), pg_temp.file(2102, 'photo'))));
  perform pg_temp.ok(
    (select count(*) = 2 from public.submission_files where submission_id = pg_temp.id(111) and replaced_at is null),
    'a photo is added next to the kept certificate');

  perform pg_temp.call(2, pg_temp.rejecting(111));
  perform pg_temp.refused(11, pg_temp.resending(111, '{"event_starts_at": "2999-01-01"}'), 'event_in_future',
    'the checks of submit apply to resend');
  perform pg_temp.refused(11, pg_temp.resending(111, '{"units": 3}'), 'bad_units', 'and the unit check');
  perform pg_temp.call(11, pg_temp.resending(111,
    '{"category_id": "patents", "activity_id": "patent", "criteria_id": "filed", "event_name": "Changed"}'));
  perform pg_temp.ok(
    pg_temp.status(111) = 'pending' and (pg_temp.row_of(111)).criteria_id = 'filed'
    and (pg_temp.row_of(111)).event_name = 'Changed', 'the details can be changed');
  perform pg_temp.call(2, pg_temp.rejecting(111));
  perform pg_temp.call(11, pg_temp.withdrawing(111));
  perform pg_temp.ok(pg_temp.status(111) = 'withdrawn' and (pg_temp.row_of(111)).rejection_reason is null,
    'a rejected one can be withdrawn');

  -- Resending into a full category starts on hold.
  perform pg_temp.submit(15, 127, 'patents/patent/filed');
  perform pg_temp.call(4, pg_temp.rejecting(127));
  perform pg_temp.call(4, pg_temp.approving(122, 10, 'x'));
  a := pg_temp.call(15, pg_temp.resending(127,
    '{"category_id": "nss_clubs", "activity_id": "book_drive", "criteria_id": "coordinator"}'));
  perform pg_temp.ok(a -> 'submission' ->> 'status' = 'on_hold', 'a resend into a full category is on hold');
end $$;

-- ---------------------------------------------------------------
-- Stage chains. Student 14: 141 other journal (5), 142 conference submitted
-- replaces 141, 143 journal submitted (10) replaces 142. 142 is rejected.
-- One work, so 10 count. Split apart it would be 5 + 10.
-- ---------------------------------------------------------------
do $$
declare
  c record;
begin
  perform pg_temp.submit(14, 141, 'publications/publication/other_published', '2025-02-01');
  perform pg_temp.submit(14, 142, 'publications/publication/scopus_conference_submitted', '2025-02-02',
                         format(', p_supersedes_id => %L', pg_temp.id(141)));
  perform pg_temp.submit(14, 143, 'publications/publication/wos_scopus_journal_submitted', '2025-02-03',
                         format(', p_supersedes_id => %L', pg_temp.id(142)));
  perform pg_temp.call(8, pg_temp.approving(141, 5));
  perform pg_temp.call(8, pg_temp.rejecting(142));
  perform pg_temp.call(8, pg_temp.approving(143, 10));
  perform pg_temp.ok(pg_temp.counted(14) = 10, 'one chain counts 10');

  for c in select * from (values
    ('{"category_id": "patents", "activity_id": "patent", "criteria_id": "filed", "supersedes_id": null}'::jsonb,
     'moving the rejected middle stage to another category'),
    ('{"supersedes_id": null}', 'cutting its own link'),
    ('{"category_id": "patents", "activity_id": "patent", "criteria_id": "filed"}', 'changing its activity')
  ) v(changes, label) loop
    perform pg_temp.refused(14, pg_temp.resending(142, c.changes), 'stage_in_use', c.label);
    perform pg_temp.ok(pg_temp.counted(14) = 10, 'still 10');
  end loop;

  perform pg_temp.call(14, pg_temp.resending(142, '{"criteria_id": "scopus_conference_published"}'));
  perform pg_temp.ok(pg_temp.status(142) = 'pending' and pg_temp.counted(14) = 10,
    'its other details can be changed, and 10 still count');

  -- A rejected stage that nothing replaces may be moved.
  perform pg_temp.submit(14, 144, 'publications/publication/project_to_paper', '2025-02-04',
                         format(', p_supersedes_id => %L', pg_temp.id(143)));
  perform pg_temp.call(8, pg_temp.rejecting(144));
  perform pg_temp.call(14, pg_temp.resending(144,
    '{"category_id": "patents", "activity_id": "patent", "criteria_id": "filed", "supersedes_id": null}'));
  perform pg_temp.ok(pg_temp.status(144) = 'pending', 'the last stage of a chain can be moved');
end $$;

-- ---------------------------------------------------------------
-- A locked year (the lock is added directly here; the functions that lock are
-- in 012). Student A: 181 pending, 182 rejected, 183 pending in the other year.
-- ---------------------------------------------------------------
do $$
declare
  call text;
  n integer;
begin
  perform pg_temp.submit(10, 181, 'patents/patent/filed', '2025-11-10');
  perform pg_temp.submit(10, 182, 'patents/patent/filed', '2025-11-11');
  perform pg_temp.submit(10, 183, 'patents/patent/filed', '2025-03-01');
  perform pg_temp.call(1, pg_temp.rejecting(182));
  perform pg_temp.stored(10, 184, 1184);
  -- Student 15 (nss_clubs): 10 + 5 approved leaves room for the book drive.
  perform pg_temp.call(4, pg_temp.approving(122, 5, 'x'));
  perform pg_temp.submit(15, 187, 'nss_clubs/book_drive/coordinator', '2025-11-12');
  perform pg_temp.ok(pg_temp.status(124) = 'pending' and pg_temp.status(187) = 'pending', 'both wait before the lock');

  insert into public.year_locks (id, academic_year_id, admission_year, locked_by)
    values (pg_temp.id(71), pg_temp.id(62), 2024, pg_temp.id(6));

  perform pg_temp.refused(10, pg_temp.submitting(184, 'patents/patent/filed', '2025-11-12'), 'year_locked', 'submit');
  perform pg_temp.refused(10, pg_temp.resending(182, '{}', null, 'x'), 'year_locked', 'resend');
  perform pg_temp.refused(10, pg_temp.resending(182, '{"event_starts_at": "2025-03-01"}'), 'year_locked',
    'resend that moves the event out of the locked year');
  perform pg_temp.refused(10, pg_temp.withdrawing(181), 'year_locked', 'withdraw');
  perform pg_temp.refused(1, pg_temp.approving(181, 10), 'year_locked', 'approve');
  perform pg_temp.refused(1, pg_temp.rejecting(181), 'year_locked', 'reject');
  perform pg_temp.refused(1, format('public.preview_approval(%L, 10)', pg_temp.id(181)), 'year_locked', 'preview');

  -- 1 October 2025 in India starts at 30 September 18:30 UTC.
  perform pg_temp.refused(10, pg_temp.submitting(184, 'patents/patent/filed', '2025-09-30 19:00+00'), 'year_locked',
    'the day is taken in India');

  -- A 2022 student is not locked by a lock for 2024.
  perform pg_temp.submit(16, 185, 'patents/patent/filed', '2025-11-12');
  perform pg_temp.ok(pg_temp.status(185) = 'pending', 'another admission year is not locked');

  insert into public.year_lock_exceptions (year_lock_id, student_id, reason, opened_by)
    values (pg_temp.id(71), pg_temp.id(10), 'Fake reason', pg_temp.id(6));
  perform pg_temp.call(1, pg_temp.approving(181, 10));
  perform pg_temp.call(10, pg_temp.submitting(184, 'patents/patent/filed', '2025-11-12'));
  perform pg_temp.ok(pg_temp.status(181) = 'approved', 'an exception opens the year');
  perform pg_temp.refused(11, format('public.submit_submission(%L, %L, %L, %L, %L, %L, %L)', pg_temp.id(186),
    'patents', 'patent', 'filed', 'x', '2025-11-12', '[]'), 'year_locked', 'but not for another student');
  update public.year_lock_exceptions set closed_at = now(), closed_by = pg_temp.id(6)
    where year_lock_id = pg_temp.id(71);

  -- The on-hold step leaves a locked year alone.
  perform pg_temp.call(4, pg_temp.approving(122, 10, 'x'));
  perform pg_temp.ok(pg_temp.status(124) = 'on_hold' and pg_temp.status(187) = 'pending',
    'full again: the unlocked year moves on hold, the locked one stays as it is');
end $$;

rollback;

-- ---------------------------------------------------------------
-- Two sessions at the same moment. dblink opens real extra connections, so
-- the rows are committed. They are removed at the end.
--   person 20: student, person 21: their proctor
-- ---------------------------------------------------------------
create extension dblink;

-- A session that waits for the wrong thing fails instead of hanging.
set statement_timeout = '60s';

insert into public.people (id, email, full_name)
  select pg_temp.id(n), format('person.%s@example.com', n), 'Person ' || n from unnest(array[20, 21]) n;
insert into public.user_roles (person_id, role) values (pg_temp.id(20), 'student'), (pg_temp.id(21), 'proctor');
insert into public.proctor_assignments (student_id, proctor_id) values (pg_temp.id(20), pg_temp.id(21));
insert into public.academic_years (id, label, starts_on, ends_on)
  values (pg_temp.id(63), 'Two sessions', '2024-10-01', '2025-09-30');
select pg_temp.stored(20, s, s + 1000) from generate_series(201, 206) s;

-- Session "second" runs a statement and must have to wait for session "first".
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
-- commits. Returns the answer of "second".
create function pg_temp.race(first_call text, second_call text) returns jsonb
language plpgsql as $$
declare
  answer text;
begin
  perform dblink_exec('first', 'begin');
  perform * from dblink('first', 'select (' || first_call || ')::text') as t(r text);
  perform pg_temp.second_waits('select (' || second_call || ')::text');
  perform dblink_exec('first', 'commit');
  select r into answer from dblink_get_result('second') as t(r text);
  perform * from dblink_get_result('second') as t(r text);
  return answer::jsonb;
end $$;

create function pg_temp.open_as(name text, person integer) returns void
language plpgsql as $$
begin
  perform dblink_connect(name, 'host=127.0.0.1 user=postgres dbname=postgres');
  perform dblink_exec(name, format('set request.jwt.claims = %L', pg_temp.claims(person)));
  perform dblink_exec(name, 'set role authenticated');
end $$;

do $$
declare
  a jsonb;
begin
  -- The same submit, sent twice.
  perform pg_temp.open_as('first', 20);
  perform pg_temp.open_as('second', 20);
  a := pg_temp.race(
    pg_temp.submitting(201, 'nss_clubs/blood_donation/once_semester'),
    pg_temp.submitting(201, 'nss_clubs/blood_donation/once_semester'));
  perform pg_temp.ok(
    a ->> 'result' = 'already_saved'
    and (select count(*) = 1 from public.submissions where student_id = pg_temp.id(20))
    and (select count(*) = 1 from public.submission_files where submission_id = pg_temp.id(201)),
    'the second of two equal submits waits and adds nothing');
  perform dblink_disconnect('first');
  perform dblink_disconnect('second');
end $$;

select pg_temp.call(20, pg_temp.submitting(202, 'nss_clubs/blood_donation/once_semester'));
select pg_temp.call(20, pg_temp.submitting(203, 'nss_clubs/book_drive/coordinator'));
select pg_temp.call(20, pg_temp.submitting(204, 'patents/patent/filed'));
select pg_temp.call(20, pg_temp.submitting(205, 'patents/patent/filed'));
select pg_temp.call(20, pg_temp.submitting(206, 'patents/patent/filed'));

do $$
declare
  a jsonb;
begin
  perform pg_temp.open_as('first', 21);
  perform pg_temp.open_as('second', 21);

  -- Two approvals of the same submission.
  a := pg_temp.race(pg_temp.approving(204, 10), pg_temp.approving(204, 8, 'x'));
  perform pg_temp.ok(
    a ->> 'result' = 'conflict' and a ->> 'status' = 'approved' and (pg_temp.row_of(204)).awarded_points = 10,
    'the second of two approvals waits and gets a conflict');

  -- Two approvals that together fill nss_clubs: 10 + 10 = 20. Then 203 gains
  -- nothing. Neither approval alone would show that.
  a := pg_temp.race(pg_temp.approving(201, 10), pg_temp.approving(202, 10));
  perform pg_temp.ok(
    a ->> 'result' = 'ok' and pg_temp.status(203) = 'on_hold'
    and a -> 'moved' -> 0 ->> 'id' = pg_temp.id(203)::text,
    'two approvals of one student run one after the other, and 203 goes on hold');

  -- Withdraw first, then approve.
  perform dblink_disconnect('first');
  perform pg_temp.open_as('first', 20);
  a := pg_temp.race(pg_temp.withdrawing(205), pg_temp.approving(205, 10));
  perform pg_temp.ok(
    a ->> 'result' = 'conflict' and a ->> 'status' = 'withdrawn' and pg_temp.status(205) = 'withdrawn',
    'an approval sent during a withdrawal waits and gets a conflict');

  -- Approve first, then withdraw.
  perform dblink_disconnect('first');
  perform dblink_disconnect('second');
  perform pg_temp.open_as('first', 21);
  perform pg_temp.open_as('second', 20);
  a := pg_temp.race(pg_temp.approving(206, 10), pg_temp.withdrawing(206));
  perform pg_temp.ok(
    a ->> 'result' = 'conflict' and a ->> 'status' = 'approved' and pg_temp.status(206) = 'approved',
    'a withdrawal sent during an approval waits and gets a conflict');

  perform dblink_disconnect('first');
  perform dblink_disconnect('second');
end $$;

reset statement_timeout;

-- Clean up. Only a superuser can switch the triggers off like this.
begin;
set local session_replication_role = replica;
delete from public.audit_log where actor_id in (pg_temp.id(20), pg_temp.id(21));
delete from public.submission_files where submission_id in (
  select id from public.submissions where student_id = pg_temp.id(20));
delete from public.submissions where student_id = pg_temp.id(20);
delete from public.proctor_assignments where student_id = pg_temp.id(20);
delete from public.user_roles where person_id in (pg_temp.id(20), pg_temp.id(21));
delete from public.people where id in (pg_temp.id(20), pg_temp.id(21));
delete from public.academic_years where id = pg_temp.id(63);
delete from storage.objects where name like pg_temp.id(20) || '/%';
commit;

do $$ begin
  perform pg_temp.ok(
    not exists (select 1 from public.people) and not exists (select 1 from public.submissions)
    and not exists (select 1 from public.submission_files) and not exists (select 1 from public.academic_years)
    and not exists (select 1 from storage.objects),
    'the two-session rows are removed');
end $$;

drop extension dblink;
