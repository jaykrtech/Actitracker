-- Tests for 007_submissions.sql. Run through run.sh. Fake data only.
-- The checks happen in one transaction that is rolled back, except the last
-- part: two sessions can only see each other's rows if they are committed.

-- ---------------------------------------------------------------
-- Helpers (temporary, the first four are the same as in the 006 test)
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

-- Add a valid submission by Student A, with these columns changed.
create function pg_temp.add(changes jsonb default '{}') returns uuid
language plpgsql as $$
declare
  s public.submissions;
begin
  s := jsonb_populate_record(null::public.submissions, jsonb_build_object(
    'id', gen_random_uuid(), 'student_id', '00000000-0000-0000-0000-00000000000a',
    'category_id', 'nss_clubs', 'activity_id', 'blood_donation', 'criteria_id', 'once_semester',
    'event_name', 'Fake event', 'event_starts_at', '2025-01-10 10:00+05:30',
    'status', 'pending', 'flags', '{}'::jsonb, 'version', 1,
    'created_at', now(), 'updated_at', now()) || changes);
  insert into public.submissions select s.*;
  return s.id;
end $$;

-- Add a valid file to a submission, with these columns changed.
create function pg_temp.add_file(submission uuid, changes jsonb default '{}') returns uuid
language plpgsql as $$
declare
  f public.submission_files;
  file_id uuid := coalesce((changes ->> 'id')::uuid, gen_random_uuid());
begin
  f := jsonb_populate_record(null::public.submission_files, jsonb_build_object(
    'id', file_id, 'submission_id', submission, 'kind', 'certificate',
    'storage_path', concat_ws('/', (select student_id from public.submissions where id = submission), submission, file_id),
    'original_name', 'certificate.pdf', 'mime_type', 'application/pdf', 'size_bytes', 1000,
    'uploaded_at', now()) || changes);
  insert into public.submission_files select f.*;
  return f.id;
end $$;

-- The same calls as text, for refused().
create function pg_temp.adding(changes jsonb) returns text
language sql as $$ select format('select pg_temp.add(%L)', changes) $$;

create function pg_temp.adding_file(submission uuid, changes jsonb default '{}') returns text
language sql as $$ select format('select pg_temp.add_file(%L, %L)', submission, changes) $$;

create function pg_temp.changing(submission uuid, assignments text) returns text
language sql as $$ select format('update public.submissions set %s where id = %L', assignments, submission) $$;

create function pg_temp.approving(submission uuid) returns text
language sql as $$
  select pg_temp.changing(submission,
    'status = ''approved'', awarded_points = 10, reviewed_at = now(), '
    'reviewer_id = ''00000000-0000-0000-0000-000000000001''');
$$;

create function pg_temp.rejecting(submission uuid, reason text) returns text
language sql as $$
  select pg_temp.changing(submission, format(
    'status = ''rejected'', rejection_reason = %L, reviewed_at = now(), '
    'reviewer_id = ''00000000-0000-0000-0000-000000000001''', reason));
$$;

begin;

-- ---------------------------------------------------------------
-- RLS and privileges
-- ---------------------------------------------------------------
do $$
declare
  r text;
  t text;
  f text;
  definers int := 0;
  seen bigint;
begin
  foreach t in array array['rejection_reasons', 'submissions', 'submission_files', 'audit_log', 'settings', 'year_locks', 'year_lock_exceptions'] loop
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

  perform pg_temp.ok(
    not has_table_privilege('service_role', 'public.audit_log', 'INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER')
    and not has_any_column_privilege('service_role', 'public.audit_log', 'INSERT, UPDATE'),
    'service_role cannot write to audit_log');
  perform pg_temp.denied('service_role',
    'insert into public.audit_log (table_name, row_id, action, new_row) values (''x'', gen_random_uuid(), ''insert'', ''{}'')');

  foreach r in array array['anon', 'authenticated', 'service_role'] loop
    perform pg_temp.ok(not has_sequence_privilege(r, 'public.audit_log_id_seq', 'USAGE, SELECT, UPDATE'),
      r || ' has no privilege on the audit_log sequence');
    foreach f in array array['refuse_history_loss()', 'guard_close_once()', 'guard_reason_code()', 'guard_submission()',
                             'guard_submission_file()', 'guard_year_lock_exception()', 'write_audit_log()'] loop
      perform pg_temp.ok(not has_function_privilege(r, 'public.' || f, 'EXECUTE'), r || ' cannot execute ' || f);
    end loop;
  end loop;

  perform pg_temp.ok(
    (select bool_and(p.prosecdef and p.proconfig = array['search_path=""'])
     from pg_proc p
     where p.oid in ('public.guard_submission()'::regprocedure,
                     'public.guard_submission_file()'::regprocedure,
                     'public.guard_year_lock_exception()'::regprocedure,
                     'public.write_audit_log()'::regprocedure)),
    'the functions that use other tables are SECURITY DEFINER with an empty search_path');
end $$;

-- ---------------------------------------------------------------
-- Seeds, after the migrations ran twice
-- ---------------------------------------------------------------
do $$ begin
  perform pg_temp.ok(
    (select array_agg(code order by display_order) = array['name_mismatch', 'wrong_certificate', 'date_mismatch', 'unreadable', 'other']
            and bool_and(active) from public.rejection_reasons),
    'the five rejection reasons are seeded once, in order');
  perform pg_temp.ok(
    (select jsonb_object_agg(key, value) = '{"proctor_digest_pending_count": 5, "proctor_digest_oldest_days": 3}' from public.settings),
    'only the two digest thresholds are seeded');
end $$;

-- ---------------------------------------------------------------
-- Fake people, years and rules. Admission year 2025 uses version 2, where
-- one criteria, one activity and one category are retired and a walkathon
-- needs 3 days.
-- ---------------------------------------------------------------
insert into public.people (id, email, full_name, admission_year) values
  ('00000000-0000-0000-0000-00000000000a', 'student.a@example.com', 'Student A', 2024),
  ('00000000-0000-0000-0000-00000000000b', 'student.b@example.com', 'Student B', 2024),
  ('00000000-0000-0000-0000-00000000000c', 'student.c@example.com', 'Student C', 2025),
  ('00000000-0000-0000-0000-000000000001', 'proctor.one@example.com', 'Proctor One', null);

insert into public.academic_years (id, label, starts_on, ends_on) values
  ('00000000-0000-0000-0000-0000000000f1', '2024-25', '2024-10-01', '2025-09-30'),
  ('00000000-0000-0000-0000-0000000000f2', '2025-26', '2025-10-01', '2026-08-31');

do $$ begin
  perform pg_temp.copy_v1(2);
  update public.rule_criteria set retired = true where rule_set_version = 2 and category_id = 'patents' and id = 'filed';
  update public.rule_activities set retired = true where rule_set_version = 2 and category_id = 'nss_clubs' and id = 'indec';
  update public.rule_categories set retired = true where rule_set_version = 2 and id = 'sponsorship';
  update public.rule_criteria set min_units = 3 where rule_set_version = 2 and category_id = 'health';
end $$;

-- ---------------------------------------------------------------
-- Rejection reasons and settings
-- ---------------------------------------------------------------
do $$ begin
  perform pg_temp.refused('update public.rejection_reasons set code = ''name'' where code = ''name_mismatch''',
    '23514', 'rejection_reasons_code_permanent', 'changing the code of a reason');
  perform pg_temp.refused('delete from public.rejection_reasons where code = ''unreadable''',
    '23514', 'rejection_reasons_keeps_history', 'deleting a reason');
  perform pg_temp.refused('insert into public.rejection_reasons (code, label, display_order) values (''other'', ''Again'', 9)',
    '23505', 'rejection_reasons_pkey', 'duplicate reason code');

  update public.rejection_reasons set label = 'New label', active = false where code = 'unreadable';
  insert into public.rejection_reasons (code, label, display_order) values ('not_signed', 'Not signed', 6);
  perform pg_temp.ok((select label = 'New label' and not active from public.rejection_reasons where code = 'unreadable'),
    'a reason can be relabelled and switched off');

  update public.settings set value = '7', updated_at = '2000-01-01' where key = 'proctor_digest_pending_count';
  perform pg_temp.ok((select value = '7' and updated_at = now() from public.settings where key = 'proctor_digest_pending_count'),
    'a setting can be changed and records when');
end $$;

-- ---------------------------------------------------------------
-- Submissions: adding
-- ---------------------------------------------------------------
do $$
declare
  s public.submissions;
  c record;
begin
  -- Student A has no proctor assignment at all.
  insert into public.submissions (student_id, category_id, activity_id, criteria_id, event_name, event_starts_at)
    values ('00000000-0000-0000-0000-00000000000a', 'nss_clubs', 'blood_donation', 'once_semester', 'Camp', '2025-01-10 10:00+05:30')
    returning * into s;
  perform pg_temp.ok(s.status = 'pending' and s.version = 1 and s.flags = '{}' and s.units is null and s.claimed_points is null,
    'a student without a proctor can submit, and the defaults are right');

  perform pg_temp.ok(pg_temp.add('{"status":"on_hold"}') is not null, 'a submission may start on hold');
  perform pg_temp.ok(pg_temp.add('{"status":"on_hold","decision_note":"Category is full"}') is not null, 'on hold may carry a note');
  perform pg_temp.ok(pg_temp.add('{"claimed_points":0}') is not null, 'a claim of 0 is accepted');
  perform pg_temp.ok(pg_temp.add('{"claimed_points":3.8,"flags":{"late":true}}') is not null, 'one decimal and flags are accepted');
  -- 19:30 UTC on 10 January is already 11 January in India.
  perform pg_temp.ok(pg_temp.add('{"event_starts_at":"2025-01-10 19:30+00","event_ends_on":"2025-01-11"}') is not null,
    'an event may end on the day it starts in India');
  s.id := pg_temp.add('{"version":50}');
  perform pg_temp.ok((select version = 1 from public.submissions where id = s.id), 'the version always starts at 1');

  for c in select * from (values
    ('{"status":"approved","awarded_points":10,"reviewer_id":"00000000-0000-0000-0000-000000000001","reviewed_at":"2025-02-01"}',
      '23514', 'submissions_starts_undecided', 'starting as approved'),
    ('{"status":"rejected","rejection_reason":"unreadable","reviewer_id":"00000000-0000-0000-0000-000000000001","reviewed_at":"2025-02-01"}',
      '23514', 'submissions_starts_undecided', 'starting as rejected'),
    ('{"status":"withdrawn"}', '23514', 'submissions_starts_undecided', 'starting as withdrawn'),
    ('{"student_id":null}', '23502', '', 'no student'),
    ('{"student_id":"00000000-0000-0000-0000-0000000000ee"}', '23503', 'submissions_student_id_fkey', 'unknown student'),
    ('{"event_name":"  "}', '23514', 'submissions_event_name_not_blank', 'blank event name'),
    ('{"event_starts_at":null}', '23502', '', 'no start time'),
    ('{"event_starts_at":"infinity"}', '23514', 'submissions_event_start_finite', 'endless start time'),
    ('{"event_ends_on":"infinity"}', '23514', 'submissions_event_end_finite', 'endless end date'),
    ('{"event_starts_at":"2025-01-10 19:30+00","event_ends_on":"2025-01-10"}',
      '23514', 'submissions_event_dates_in_order', 'ending the day before it starts in India'),
    ('{"claimed_points":-1}', '23514', 'submissions_claimed_points_range', 'negative claim'),
    ('{"claimed_points":1.25}', '23514', 'submissions_claimed_points_range', 'claim finer than 0.1'),
    ('{"claimed_points":"NaN"}', '23514', 'submissions_claimed_points_range', 'claim that is not a number'),
    ('{"flags":[]}', '23514', 'submissions_flags_object', 'flags that are not an object'),
    ('{"decision_note":"x"}', '23514', 'submissions_decision_fits_status', 'pending with a note'),
    ('{"status":"on_hold","decision_note":" "}', '23514', 'submissions_decision_note_not_blank', 'on hold with a blank note'),
    ('{"status":"on_hold","awarded_points":5}', '23514', 'submissions_decision_fits_status', 'on hold with points')
  ) as v(changes, want_state, want_constraint, label) loop
    perform pg_temp.refused(pg_temp.adding(c.changes::jsonb), c.want_state, c.want_constraint, c.label);
  end loop;
end $$;

-- ---------------------------------------------------------------
-- Submissions: the rules
-- ---------------------------------------------------------------
do $$
declare
  walk constant jsonb := '{"category_id":"health","activity_id":"walkathon","criteria_id":"per_day","units":3}';
  filed constant jsonb := '{"category_id":"patents","activity_id":"patent","criteria_id":"filed"}';
  exam constant jsonb := '{"category_id":"qualifying_exams","activity_id":"exam","criteria_id":"appeared"}';
  c_2025 constant jsonb := '{"student_id":"00000000-0000-0000-0000-00000000000c"}';
  c record;
  old_filed uuid;
  x uuid;
  y uuid;
begin
  -- Ids
  for c in select * from (values
    ('{"criteria_id":"nope"}', 'unknown criteria'),
    ('{"criteria_id":"coordinator"}', 'criteria of another activity'),
    ('{"category_id":"health"}', 'activity of another category'),
    ('{"category_id":null}', 'no category'),
    ('{"activity_id":null}', 'no activity'),
    ('{"criteria_id":null}', 'no criteria')
  ) as v(changes, label) loop
    perform pg_temp.refused(pg_temp.adding(c.changes::jsonb), '23514', 'submissions_rule_active', c.label);
  end loop;
  perform pg_temp.ok(
    (select count(*) = 3 and bool_and(attnotnull) from pg_attribute
     where attrelid = 'public.submissions'::regclass and attname in ('category_id', 'activity_id', 'criteria_id')),
    'the three rule ids are also not null in the table');

  -- A draft does not count, a published version counts for its year only.
  old_filed := pg_temp.add(filed || c_2025);
  update public.rule_sets set status = 'published', published_at = now() where version = 2;
  insert into public.rule_assignments (admission_year, rule_set_version) values (2025, 2);

  perform pg_temp.refused(pg_temp.adding(filed || c_2025), '23514', 'submissions_rule_active', 'retired criteria');
  perform pg_temp.refused(pg_temp.adding(c_2025 || '{"activity_id":"indec","criteria_id":"once_year"}'),
    '23514', 'submissions_rule_active', 'retired activity');
  perform pg_temp.refused(
    pg_temp.adding(c_2025 || '{"category_id":"sponsorship","activity_id":"sponsorship","criteria_id":"per_rupee","units":10000}'),
    '23514', 'submissions_rule_active', 'retired category');
  perform pg_temp.ok(pg_temp.add(filed) is not null, 'the same criteria is still open to another admission year');
  x := pg_temp.add(c_2025);
  perform pg_temp.refused(pg_temp.changing(x, 'category_id = ''patents'', activity_id = ''patent'', criteria_id = ''filed'''),
    '23514', 'submissions_rule_active', 'changing to a retired criteria');
  execute pg_temp.changing(x, 'category_id = ''patents'', activity_id = ''patent'', criteria_id = ''granted''');
  perform pg_temp.ok((select criteria_id = 'granted' from public.submissions where id = x), 'the criteria can be changed to an active one');
  execute pg_temp.approving(old_filed);
  perform pg_temp.ok((select status = 'approved' from public.submissions where id = old_filed),
    'a submission whose criteria was retired later can still be decided');

  -- Units
  x := pg_temp.add(walk || '{"units":1}');
  perform pg_temp.ok(x is not null, 'perUnit with the minimum units');
  perform pg_temp.ok(pg_temp.add(walk || c_2025) is not null, 'perUnit with the higher minimum of another year');
  perform pg_temp.refused(pg_temp.adding(walk || c_2025 || '{"units":2}'), '23514', 'submissions_units_fit_rule', 'units below min_units');
  perform pg_temp.refused(pg_temp.adding(walk || '{"units":null}'), '23514', 'submissions_units_fit_rule', 'perUnit without units');
  perform pg_temp.refused(pg_temp.adding(walk || '{"units":1.5}'), '23514', 'submissions_units_whole', 'part of a unit');
  perform pg_temp.refused(pg_temp.adding(walk || '{"units":"NaN"}'), '23514', 'submissions_units_whole', 'units that are not a number');
  perform pg_temp.refused(pg_temp.adding('{"units":1}'), '23514', 'submissions_units_fit_rule', 'units on a fixed criteria');
  perform pg_temp.refused(pg_temp.adding('{"activity_id":"other_club_activity","criteria_id":"certified","units":1}'),
    '23514', 'submissions_units_fit_rule', 'units on an assessed criteria');
  perform pg_temp.refused(pg_temp.changing(x, 'units = null'), '23514', 'submissions_units_fit_rule', 'removing the units');
  execute pg_temp.changing(x, 'units = 4');
  perform pg_temp.ok((select units = 4 from public.submissions where id = x), 'the units can be changed');

  -- Stages
  x := pg_temp.add(exam);
  y := pg_temp.add(exam || jsonb_build_object('criteria_id', 'qualified', 'supersedes_id', x));
  perform pg_temp.ok(y is not null, 'a later stage can replace an earlier one');
  perform pg_temp.refused(pg_temp.adding(filed || jsonb_build_object('supersedes_id', x)),
    '23514', 'submissions_supersedes_same_work', 'replacing a stage of another activity');
  perform pg_temp.refused(pg_temp.adding(exam || jsonb_build_object('supersedes_id', x, 'student_id', '00000000-0000-0000-0000-00000000000b')),
    '23514', 'submissions_supersedes_same_work', 'replacing another student''s submission');
  perform pg_temp.refused(pg_temp.adding(jsonb_build_object('supersedes_id', pg_temp.add())),
    '23514', 'submissions_supersedes_same_work', 'replacing in an activity without stages');
  perform pg_temp.refused(pg_temp.adding(exam || jsonb_build_object('supersedes_id', gen_random_uuid())),
    '23503', 'submissions_supersedes_id_fkey', 'replacing an unknown submission');
  perform pg_temp.refused(pg_temp.changing(x, 'supersedes_id = id'),
    '23514', 'submissions_supersedes_not_self', 'replacing itself');
  perform pg_temp.refused(pg_temp.changing(y, 'category_id = ''patents'', activity_id = ''patent'', criteria_id = ''granted'''),
    '23514', 'submissions_supersedes_same_work', 'moving a later stage to another activity');

  delete from public.rule_assignments;
  perform pg_temp.refused(pg_temp.adding('{}'), '23514', 'submissions_rule_active', 'no rule set for the student');
  insert into public.rule_assignments (admission_year, rule_set_version) values (null, 1), (2025, 2);
end $$;

-- ---------------------------------------------------------------
-- Submissions: decisions
-- ---------------------------------------------------------------
do $$
declare
  by_proctor constant text := ', reviewed_at = now(), reviewer_id = ''00000000-0000-0000-0000-000000000001''';
  approved constant text := 'status = ''approved'', awarded_points = 10' || by_proctor;
  rejected constant text := 'status = ''rejected'', rejection_reason = ''unreadable''' || by_proctor;
  x uuid := pg_temp.add();
  c record;
begin
  for c in select * from (values
    (approved || ', awarded_points = null', 'submissions_decision_fits_status', 'approved without points'),
    (approved || ', awarded_points = 0', 'submissions_awarded_points_range', 'approved with 0 points'),
    (approved || ', awarded_points = 1.25', 'submissions_awarded_points_range', 'points finer than 0.1'),
    (approved || ', awarded_points = ''NaN''', 'submissions_awarded_points_range', 'points that are not a number'),
    (approved || ', reviewer_id = null', 'submissions_decision_fits_status', 'approved without a reviewer'),
    (approved || ', reviewed_at = null', 'submissions_decision_fits_status', 'approved without a time'),
    (approved || ', rejection_reason = ''unreadable''', 'submissions_decision_fits_status', 'approved with a rejection reason'),
    (approved || ', reviewer_id = student_id', 'submissions_reviewer_not_student', 'approving your own submission'),
    (rejected || ', rejection_reason = null', 'submissions_decision_fits_status', 'rejected without a reason'),
    (rejected || ', reviewer_id = null', 'submissions_decision_fits_status', 'rejected without a reviewer'),
    (rejected || ', reviewed_at = null', 'submissions_decision_fits_status', 'rejected without a time'),
    (rejected || ', awarded_points = 5', 'submissions_decision_fits_status', 'rejected with points'),
    (rejected || ', rejection_reason = ''other''', 'submissions_decision_fits_status', 'rejected as "other" without a note'),
    (rejected || ', rejection_reason = ''other'', decision_note = '' ''', 'submissions_decision_note_not_blank', 'rejected as "other" with a blank note'),
    ('status = ''lost''', 'submissions_status_known', 'unknown status'),
    ('awarded_points = 10', 'submissions_decision_fits_status', 'pending with points'),
    ('rejection_reason = ''unreadable''', 'submissions_decision_fits_status', 'pending with a rejection reason'),
    ('reviewer_id = ''00000000-0000-0000-0000-000000000001''', 'submissions_decision_fits_status', 'pending with a reviewer'),
    ('reviewed_at = now()', 'submissions_decision_fits_status', 'pending with a review time'),
    ('status = ''withdrawn'', decision_note = ''x''', 'submissions_decision_fits_status', 'withdrawn with a note')
  ) as v(assignments, want_constraint, label) loop
    -- A column may be set only once, so the last value given wins.
    perform pg_temp.refused(
      pg_temp.changing(x, (
        select string_agg(last.part, ', ')
        from (select distinct on (split_part(p.part, ' = ', 1)) p.part
              from regexp_split_to_table(c.assignments, ', ') with ordinality as p(part, n)
              order by split_part(p.part, ' = ', 1), p.n desc) last)),
      '23514', c.want_constraint, c.label);
  end loop;
  perform pg_temp.refused(pg_temp.rejecting(x, 'nope'), '23503', 'submissions_rejection_reason_fkey', 'unknown rejection reason');

  perform pg_temp.ok((select version = 1 and status = 'pending' from public.submissions where id = x), 'refused changes leave the row as it was');

  execute pg_temp.rejecting(x, 'unreadable');
  perform pg_temp.ok((select status = 'rejected' and version = 2 from public.submissions where id = x), 'rejecting with a reason');
  execute pg_temp.changing(x, 'rejection_reason = ''other'', decision_note = ''Stamp is missing''');
  perform pg_temp.ok((select rejection_reason = 'other' from public.submissions where id = x), 'rejecting as "other" with a note');
  execute pg_temp.changing(x, 'status = ''pending'', rejection_reason = null, decision_note = null, reviewer_id = null, reviewed_at = null');
  perform pg_temp.ok((select status = 'pending' and version = 4 from public.submissions where id = x), 'a rejected submission can be sent again');
  execute pg_temp.approving(x);
  perform pg_temp.ok((select status = 'approved' and version = 5 from public.submissions where id = x), 'approving with points');
  execute pg_temp.changing(x, 'awarded_points = 7.5, decision_note = ''Lowered''');
  perform pg_temp.ok((select awarded_points = 7.5 from public.submissions where id = x), 'an approval can carry a note');
end $$;

-- ---------------------------------------------------------------
-- Submissions: version, frozen columns, withdrawing, deleting
-- ---------------------------------------------------------------
do $$
declare
  x uuid := pg_temp.add('{"created_at":"2025-01-11","updated_at":"2025-01-11"}');
  y uuid := pg_temp.add();
  z uuid := pg_temp.add();
begin
  execute pg_temp.changing(x, 'version = 99, updated_at = ''2000-01-01''');
  perform pg_temp.ok((select version = 2 and updated_at = now() from public.submissions where id = x),
    'an update raises the version by 1 and sets updated_at, whatever was sent');

  perform pg_temp.refused(pg_temp.changing(x, 'id = gen_random_uuid()'), '23514', 'submissions_identity_frozen', 'changing the id');
  perform pg_temp.refused(pg_temp.changing(x, 'student_id = ''00000000-0000-0000-0000-00000000000b'''),
    '23514', 'submissions_identity_frozen', 'changing the student');
  perform pg_temp.refused(pg_temp.changing(x, 'created_at = now()'), '23514', 'submissions_identity_frozen', 'changing created_at');

  execute pg_temp.approving(x);
  perform pg_temp.refused(pg_temp.changing(x, 'status = ''withdrawn'', awarded_points = null, reviewer_id = null, reviewed_at = null'),
    '23514', 'submissions_approved_not_withdrawn', 'withdrawing an approved submission');

  execute pg_temp.changing(y, 'status = ''withdrawn''');
  perform pg_temp.ok((select status = 'withdrawn' from public.submissions where id = y), 'a pending submission can be withdrawn');
  perform pg_temp.refused(pg_temp.changing(y, 'status = ''pending'''), '23514', 'submissions_withdrawn_frozen', 'reopening a withdrawn submission');
  perform pg_temp.refused(pg_temp.changing(y, 'event_name = ''x'''), '23514', 'submissions_withdrawn_frozen', 'editing a withdrawn submission');

  execute pg_temp.rejecting(z, 'unreadable');
  execute pg_temp.changing(z, 'status = ''withdrawn'', rejection_reason = null, reviewer_id = null, reviewed_at = null');
  perform pg_temp.ok((select status = 'withdrawn' from public.submissions where id = z), 'a rejected submission can be withdrawn');

  perform pg_temp.refused('delete from public.submissions', '23514', 'submissions_keeps_history', 'deleting submissions');
  perform pg_temp.refused('truncate public.submissions cascade', '23514', 'submissions_keeps_history', 'truncating submissions');
end $$;

-- ---------------------------------------------------------------
-- Files
-- ---------------------------------------------------------------
do $$
declare
  x uuid := pg_temp.add();
  other uuid := pg_temp.add('{"student_id":"00000000-0000-0000-0000-00000000000b"}');
  cert uuid;
  photo uuid;
  c record;
begin
  cert := pg_temp.add_file(x);
  perform pg_temp.ok((select version = 2 from public.submissions where id = x), 'adding a file raises the version of the submission');
  photo := pg_temp.add_file(x, '{"kind":"photo","mime_type":"image/jpeg"}');
  perform pg_temp.ok(photo is not null and pg_temp.add_file(x, '{"kind":"photo","mime_type":"image/png","size_bytes":2097152}') is not null
    and pg_temp.add_file(x, '{"kind":"other"}') is not null, 'several photos and other files, up to 2 MB');

  perform pg_temp.refused(pg_temp.adding_file(x), '23505', 'submission_files_one_certificate_idx', 'second current certificate');
  for c in select * from (values
    ('{"kind":"video"}', 'submission_files_kind_known', 'unknown kind'),
    ('{"kind":"other","mime_type":"text/html"}', 'submission_files_mime_type_known', 'unknown type'),
    ('{"kind":"other","size_bytes":0}', 'submission_files_size_range', 'empty file'),
    ('{"kind":"other","size_bytes":2097153}', 'submission_files_size_range', 'file above 2 MB'),
    ('{"kind":"other","original_name":" "}', 'submission_files_original_name_not_blank', 'blank file name'),
    ('{"kind":"other","storage_path":"somewhere/else"}', 'submission_files_path_matches', 'path without the ids'),
    ('{"kind":"other","replaced_at":"2025-01-01"}', 'submission_files_starts_open', 'adding a file that is already replaced')
  ) as v(changes, want_constraint, label) loop
    perform pg_temp.refused(pg_temp.adding_file(x, c.changes::jsonb), '23514', c.want_constraint, c.label);
  end loop;
  perform pg_temp.refused(
    pg_temp.adding_file(x, (select jsonb_build_object('kind', 'other', 'storage_path', storage_path) from public.submission_files where id = photo)),
    '23514', 'submission_files_path_matches', 'path of another file');
  perform pg_temp.ok(
    exists (select 1 from pg_constraint where conname = 'submission_files_storage_path_key' and contype = 'u'),
    'the storage path is unique');
  perform pg_temp.refused(
    format('insert into public.submission_files (submission_id, kind, storage_path, original_name, mime_type, size_bytes) '
           'values (%L, ''other'', ''x'', ''x'', ''image/png'', 1)', gen_random_uuid()),
    '23503', 'submission_files_submission_id_fkey', 'file for an unknown submission');

  -- Frozen, except replaced_at once
  for c in select * from (values
    ('kind = ''other'''), ('original_name = ''x'''), ('size_bytes = 5'), ('storage_path = ''x'''), ('id = gen_random_uuid()'),
    ('uploaded_at = ''2020-01-01'''), ('replaced_at = null'), ('replaced_at = now(), size_bytes = 5')
  ) as v(assignments) loop
    perform pg_temp.refused(format('update public.submission_files set %s where id = %L', c.assignments, cert),
      '23514', 'submission_files_frozen', 'changing a file: ' || c.assignments);
  end loop;
  perform pg_temp.refused(format('update public.submission_files set submission_id = %L where id = %L', other, cert),
    '23514', 'submission_files_frozen', 'moving a file to another submission');
  perform pg_temp.refused(format('update public.submission_files set replaced_at = ''2020-01-01'' where id = %L', cert),
    '23514', 'submission_files_dates_in_order', 'replaced before it was uploaded');

  update public.submission_files set replaced_at = now() where id = cert;
  perform pg_temp.ok((select replaced_at is not null from public.submission_files where id = cert), 'a certificate can be marked as replaced');
  perform pg_temp.refused(format('update public.submission_files set replaced_at = now() + interval ''1 day'' where id = %L', cert),
    '23514', 'submission_files_frozen', 'setting replaced_at twice');
  perform pg_temp.refused(format('update public.submission_files set replaced_at = null where id = %L', cert),
    '23514', 'submission_files_frozen', 'clearing replaced_at');
  cert := pg_temp.add_file(x);
  perform pg_temp.ok(cert is not null, 'a new certificate can follow the replaced one');

  perform pg_temp.refused('delete from public.submission_files', '23514', 'submission_files_keeps_history', 'deleting files');
  perform pg_temp.refused('truncate public.submission_files', '23514', 'submission_files_keeps_history', 'truncating files');

  -- By status
  execute pg_temp.approving(x);
  perform pg_temp.refused(pg_temp.adding_file(x, '{"kind":"photo"}'), '23514', 'submission_files_submission_open', 'adding a file after approval');
  perform pg_temp.refused(format('update public.submission_files set replaced_at = now() where id = %L', cert),
    '23514', 'submission_files_submission_open', 'replacing a file after approval');
  execute pg_temp.rejecting(other, 'unreadable');
  perform pg_temp.ok(pg_temp.add_file(other) is not null, 'a file can be added after rejection');
  execute pg_temp.changing(other, 'status = ''withdrawn'', rejection_reason = null, reviewer_id = null, reviewed_at = null');
  perform pg_temp.refused(pg_temp.adding_file(other, '{"kind":"photo"}'), '23514', 'submission_files_submission_open', 'adding a file after withdrawal');
  perform pg_temp.ok(pg_temp.add_file(pg_temp.add('{"status":"on_hold"}')) is not null, 'a file can be added while on hold');
end $$;

-- ---------------------------------------------------------------
-- Year locks and exceptions
-- ---------------------------------------------------------------
do $$
declare
  p1 constant text := '''00000000-0000-0000-0000-000000000001''';
  a constant text := '''00000000-0000-0000-0000-00000000000a''';
  lock_it constant text := 'insert into public.year_locks (academic_year_id, admission_year, locked_by) values (''00000000-0000-0000-0000-0000000000f1'', 2024, ' || p1 || ') returning id';
  unlock_it constant text := 'update public.year_locks set unlocked_by = ' || p1 || ', unlocked_at = now(), unlock_reason = ';
  l uuid;
  e uuid;
  except_it text;
begin
  execute lock_it into l;
  perform pg_temp.ok((select locked_at = now() and unlocked_at is null from public.year_locks where id = l), 'a year can be locked');
  perform pg_temp.refused(lock_it, '23505', 'year_locks_one_open_idx', 'second open lock for the same pair');
  insert into public.year_locks (academic_year_id, admission_year, locked_by) values
    ('00000000-0000-0000-0000-0000000000f1', 2025, '00000000-0000-0000-0000-000000000001'),
    ('00000000-0000-0000-0000-0000000000f2', 2024, '00000000-0000-0000-0000-000000000001');
  perform pg_temp.ok((select count(*) = 3 from public.year_locks), 'another batch and another year can be locked too');
  perform pg_temp.refused('insert into public.year_locks (academic_year_id, admission_year) values (''00000000-0000-0000-0000-0000000000f2'', 2025)',
    '23502', '', 'locking without saying who');
  perform pg_temp.refused('insert into public.year_locks (academic_year_id, admission_year, locked_by) values (''00000000-0000-0000-0000-0000000000f2'', 1999, ' || p1 || ')',
    '23514', 'year_locks_admission_year_range', 'locking an admission year before 2000');
  perform pg_temp.refused('insert into public.year_locks (academic_year_id, admission_year, locked_by, unlocked_by, unlocked_at, unlock_reason) '
    'values (''00000000-0000-0000-0000-0000000000f2'', 2025, ' || p1 || ', ' || p1 || ', now(), ''x'')',
    '23514', 'year_locks_starts_open', 'adding a lock that is already unlocked');

  -- Exceptions
  except_it := format('insert into public.year_lock_exceptions (year_lock_id, student_id, reason, opened_by) values (%L, %s, ''Hospital'', %s) returning id', l, a, p1);
  execute except_it into e;
  perform pg_temp.ok(e is not null, 'one student can be unlocked within a lock');
  perform pg_temp.refused(except_it, '23505', 'year_lock_exceptions_one_open_idx', 'second open exception for the same student');
  perform pg_temp.refused(replace(except_it, 'Hospital', ' '), '23514', 'year_lock_exceptions_reason_not_blank', 'exception with a blank reason');
  perform pg_temp.refused(replace(except_it, '''Hospital''', 'null'), '23502', '', 'exception without a reason');
  perform pg_temp.refused(replace(except_it, a, '''00000000-0000-0000-0000-00000000000c'''),
    '23514', 'year_lock_exceptions_same_admission_year', 'exception for a student of another batch');
  perform pg_temp.refused(replace(except_it, a, p1),
    '23514', 'year_lock_exceptions_same_admission_year', 'exception for a person without an admission year');
  perform pg_temp.refused(format('update public.year_lock_exceptions set closed_at = now() where id = %L', e),
    '23514', 'year_lock_exceptions_close_complete', 'closing an exception without saying who');
  perform pg_temp.refused(format('update public.year_lock_exceptions set reason = ''x'' where id = %L', e),
    '23514', 'year_lock_exceptions_frozen', 'changing the reason of an exception');
  update public.year_lock_exceptions set closed_at = now(), closed_by = '00000000-0000-0000-0000-000000000001' where id = e;
  perform pg_temp.refused(format('update public.year_lock_exceptions set closed_at = null, closed_by = null where id = %L', e),
    '23514', 'year_lock_exceptions_frozen', 'reopening an exception');
  execute except_it into e;
  perform pg_temp.ok((select count(*) = 2 from public.year_lock_exceptions), 'a closed exception is kept and a new one can be opened');

  -- Unlocking
  perform pg_temp.refused(unlock_it || format('null where id = %L', l), '23514', 'year_locks_unlock_complete', 'unlocking without a reason');
  perform pg_temp.refused(unlock_it || format(''' '' where id = %L', l), '23514', 'year_locks_unlock_reason_not_blank', 'unlocking with a blank reason');
  perform pg_temp.refused(format('update public.year_locks set unlocked_at = now(), unlock_reason = ''x'' where id = %L', l),
    '23514', 'year_locks_unlock_complete', 'unlocking without saying who');
  perform pg_temp.refused(format('update public.year_locks set locked_by = %s where id = %L', a, l),
    '23514', 'year_locks_frozen', 'changing who locked');
  execute unlock_it || format('''Wrong year'' where id = %L', l);
  perform pg_temp.ok((select unlock_reason = 'Wrong year' from public.year_locks where id = l), 'unlocking with who, when and why');
  perform pg_temp.refused(unlock_it || format('''Another'' where id = %L', l), '23514', 'year_locks_frozen', 'unlocking twice');
  perform pg_temp.refused(replace(except_it, a, '''00000000-0000-0000-0000-00000000000b'''),
    '23514', 'year_lock_exceptions_lock_open', 'exception in a lock that is no longer in force');
  execute lock_it;
  perform pg_temp.ok((select count(*) = 2 from public.year_locks where admission_year = 2024 and academic_year_id = '00000000-0000-0000-0000-0000000000f1'),
    'the year can be locked again and the old lock is kept');

  perform pg_temp.refused('delete from public.year_locks', '23514', 'year_locks_keeps_history', 'deleting locks');
  perform pg_temp.refused('truncate public.year_locks cascade', '23514', 'year_locks_keeps_history', 'truncating locks');
  perform pg_temp.refused('delete from public.year_lock_exceptions', '23514', 'year_lock_exceptions_keeps_history', 'deleting exceptions');
  perform pg_temp.refused('truncate public.year_lock_exceptions', '23514', 'year_lock_exceptions_keeps_history', 'truncating exceptions');
end $$;

-- ---------------------------------------------------------------
-- Audit log
-- ---------------------------------------------------------------
do $$
declare
  t text;
begin
  foreach t in array array['submissions', 'submission_files', 'year_locks', 'year_lock_exceptions'] loop
    perform pg_temp.ok(
      exists (select 1 from public.audit_log where table_name = t and action = 'insert' and old_row is null)
      and exists (select 1 from public.audit_log where table_name = t and action = 'update' and old_row <> new_row),
      'inserts and updates are logged for ' || t);
  end loop;
  perform pg_temp.ok(
    (select count(*) from public.audit_log where table_name = 'submissions') = (select sum(version) from public.submissions),
    'every version of every submission has one log row');
  perform pg_temp.ok((select bool_and(actor_id is null) from public.audit_log), 'without a sign-in the actor is empty');

  perform pg_temp.refused('update public.audit_log set actor_id = null', '23514', 'audit_log_keeps_history', 'changing the log');
  perform pg_temp.refused('delete from public.audit_log', '23514', 'audit_log_keeps_history', 'deleting from the log');
  perform pg_temp.refused('truncate public.audit_log', '23514', 'audit_log_keeps_history', 'truncating the log');
  perform pg_temp.refused('truncate public.people cascade', '23514', 'submissions_keeps_history', 'emptying the tables through people');
end $$;

-- A signed-in student who may only insert: the triggers must still be able to
-- read the rules, raise the version and write the log. These grants are test
-- only and are rolled back.
grant insert on public.submissions, public.submission_files to authenticated;
create policy test_insert on public.submissions for insert to authenticated with check (true);
create policy test_insert on public.submission_files for insert to authenticated with check (true);
select set_config('request.jwt.claims', '{"email":"student.a@example.com"}', true) \g /dev/null
set local role authenticated;
insert into public.submissions (id, student_id, category_id, activity_id, criteria_id, event_name, event_starts_at) values
  ('00000000-0000-0000-0000-0000000000d1', '00000000-0000-0000-0000-00000000000a', 'nss_clubs', 'blood_donation', 'once_semester', 'Signed in', '2025-01-10');
insert into public.submission_files (id, submission_id, kind, storage_path, original_name, mime_type, size_bytes) values
  ('00000000-0000-0000-0000-0000000000d2', '00000000-0000-0000-0000-0000000000d1', 'certificate',
   '00000000-0000-0000-0000-00000000000a/00000000-0000-0000-0000-0000000000d1/00000000-0000-0000-0000-0000000000d2', 'c.pdf', 'application/pdf', 1);
reset role;

do $$ begin
  perform pg_temp.ok((select version = 2 from public.submissions where id = '00000000-0000-0000-0000-0000000000d1'),
    'a file from a user who cannot update submissions still raises the version');
  perform pg_temp.ok(
    (select count(*) = 3 and bool_and(actor_id = '00000000-0000-0000-0000-00000000000a') from public.audit_log
     where row_id in ('00000000-0000-0000-0000-0000000000d1', '00000000-0000-0000-0000-0000000000d2')),
    'the log records who was signed in, though that user cannot write to it');
end $$;

rollback;

-- ---------------------------------------------------------------
-- Two sessions at the same moment. dblink opens real extra connections, so
-- the rows are committed. They are removed at the end.
-- ---------------------------------------------------------------
create extension dblink;

insert into public.people (id, email, full_name) values
  ('00000000-0000-0000-0000-00000000000a', 'student.a@example.com', 'Student A'),
  ('00000000-0000-0000-0000-000000000001', 'proctor.one@example.com', 'Proctor One');
insert into public.submissions (id, student_id, category_id, activity_id, criteria_id, event_name, event_starts_at)
  select id::uuid, '00000000-0000-0000-0000-00000000000a', 'nss_clubs', 'blood_donation', 'once_semester', 'Two sessions', '2025-01-10'
  from unnest(array['00000000-0000-0000-0000-0000000000e1', '00000000-0000-0000-0000-0000000000e2']) as id;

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

do $$
declare
  approve constant text := 'update public.submissions set status = ''approved'', awarded_points = 10, reviewed_at = now(), '
    'reviewer_id = ''00000000-0000-0000-0000-000000000001'' where version = 1 and id = ';
  add_file constant text := 'insert into public.submission_files (id, submission_id, kind, storage_path, original_name, mime_type, size_bytes) '
    'select f, s, ''certificate'', concat_ws(''/'', ''00000000-0000-0000-0000-00000000000a'', s, f), ''c.pdf'', ''application/pdf'', 1 '
    'from (select gen_random_uuid() as f, %L::uuid as s) ids';
  e1 constant text := '00000000-0000-0000-0000-0000000000e1';
  e2 constant text := '00000000-0000-0000-0000-0000000000e2';
  outcome text;
begin
  perform dblink_connect('first', 'host=127.0.0.1 user=postgres dbname=postgres');
  perform dblink_connect('second', 'host=127.0.0.1 user=postgres dbname=postgres');

  -- The approval comes first, the file second.
  perform dblink_exec('first', 'begin');
  perform dblink_exec('first', approve || quote_literal(e1));
  perform pg_temp.second_waits(format(add_file, e1));
  perform dblink_exec('first', 'commit');
  begin
    select r into outcome from dblink_get_result('second') as t(r text);
  exception when check_violation then
    outcome := sqlerrm;
  end;
  perform pg_temp.ok(outcome like '%is approved: its files cannot be changed', 'a file sent during an approval waits and is refused');
  perform pg_temp.ok(not exists (select 1 from public.submission_files where submission_id = e1::uuid), 'and it is not saved');
  perform * from dblink_get_result('second') as t(r text);

  -- The file comes first, the approval of version 1 second.
  perform dblink_exec('first', 'begin');
  perform dblink_exec('first', format(add_file, e2));
  perform pg_temp.second_waits(approve || quote_literal(e2));
  perform dblink_exec('first', 'commit');
  select r into outcome from dblink_get_result('second') as t(r text);
  perform pg_temp.ok(outcome = 'UPDATE 0', 'an approval of the old version sent during a file change waits and changes nothing');
  perform pg_temp.ok((select status = 'pending' and version = 2 from public.submissions where id = e2::uuid), 'and the submission is still pending');

  perform dblink_disconnect('first');
  perform dblink_disconnect('second');
end $$;

-- Clean up. Only a superuser can switch the triggers off like this.
begin;
set local session_replication_role = replica;
delete from public.audit_log
  where row_id in ('00000000-0000-0000-0000-0000000000e1', '00000000-0000-0000-0000-0000000000e2')
     or new_row ->> 'submission_id' in ('00000000-0000-0000-0000-0000000000e1', '00000000-0000-0000-0000-0000000000e2');
delete from public.submission_files
  where submission_id in ('00000000-0000-0000-0000-0000000000e1', '00000000-0000-0000-0000-0000000000e2');
delete from public.submissions
  where id in ('00000000-0000-0000-0000-0000000000e1', '00000000-0000-0000-0000-0000000000e2');
delete from public.people
  where id in ('00000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-000000000001');
commit;

do $$ begin
  perform pg_temp.ok(
    not exists (
      select 1 from public.audit_log
      where row_id in ('00000000-0000-0000-0000-0000000000e1', '00000000-0000-0000-0000-0000000000e2')
         or new_row ->> 'submission_id' in ('00000000-0000-0000-0000-0000000000e1', '00000000-0000-0000-0000-0000000000e2'))
    and not exists (
      select 1 from public.submission_files
      where submission_id in ('00000000-0000-0000-0000-0000000000e1', '00000000-0000-0000-0000-0000000000e2'))
    and not exists (
      select 1 from public.submissions
      where id in ('00000000-0000-0000-0000-0000000000e1', '00000000-0000-0000-0000-0000000000e2'))
    and not exists (
      select 1 from public.people
      where id in ('00000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-000000000001')),
    'the two-session rows are removed');
end $$;

drop extension dblink;
