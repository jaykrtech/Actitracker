-- 011_decisions.sql
-- V2-08: submit, resend, withdraw, approve and reject. These functions are
-- the only way in which the app changes a submission. Table rights stay as in
-- 009: reading only. The audit log is filled by the triggers from 007.
--
--   student  submit_submission, resend_submission, withdraw_submission
--   proctor  preview_approval, approve_submission, reject_submission
--
-- The person is always current_person_id(), never a parameter.
--
-- Answers: a function returns {"result": "ok", ...}. If the submission is no
-- longer the version that the person saw, it changes nothing and returns
-- {"result": "conflict", "status": ..., "version": ...}. Every other refusal
-- is an error with a short fixed code in DETAIL.
--
-- Locks, always in this order: the student's row in people, then (for a
-- proctor) the assignment, then the submission. So two changes for the same
-- student run one after the other. The reads after a lock see what the change
-- before them saved (read committed, which is what the API uses).
--
-- One transaction: if anything fails, nothing is kept. Safe to run more than
-- once. Run it again after re-running 005, 006, 007 or 008.

begin;

-- What the student writes to the proctor when sending a submission again.
alter table public.submissions add column if not exists student_note text
  constraint submissions_student_note_not_blank check (length(btrim(student_note)) > 0);

-- ---------------------------------------------------------------
-- Internal. Nobody using the app can call these.
-- ---------------------------------------------------------------
create or replace function public.refuse(code text)
returns void
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'Refused: %', code using detail = code;
end $$;

create or replace function public.lock_student(student uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- "no key update" does not block the foreign keys that point at this row.
  perform 1 from public.people p where p.id = student for no key update;
end $$;

-- Is this day closed for this student? A day is closed while the lock of its
-- academic year and the student's admission year is in force, unless the
-- student has an open exception.
create or replace function public.year_is_locked(student uuid, day date)
returns boolean
language sql
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.people p
    join public.year_locks l on l.admission_year = p.admission_year and l.unlocked_at is null
    join public.academic_years y on y.id = l.academic_year_id and day between y.starts_on and y.ends_on
    where p.id = student
      and not exists (
        select 1 from public.year_lock_exceptions e
        where e.year_lock_id = l.id and e.student_id = student and e.closed_at is null));
$$;

-- The caller as a student.
create or replace function public.acting_student()
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := public.current_person_id();
begin
  if me is null or not public.has_role('student') then
    perform public.refuse('not_allowed');
  end if;
  return me;
end $$;

-- The checks of the details, for submit and resend.
create or replace function public.check_submission_details(
  student uuid, submission uuid, category text, activity text, criteria text,
  event_name text, starts_at timestamptz, ends_on date, units numeric,
  claimed numeric, supersedes uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  rule_version integer;
  rule record;
  day date;
  today date := (now() at time zone 'Asia/Kolkata')::date;
begin
  rule_version := public.rule_set_for_admission_year(
    (select p.admission_year from public.people p where p.id = student));
  if rule_version is null then
    perform public.refuse('no_rules');
  end if;

  select k.point_type, k.min_units into rule
  from public.rule_criteria k
  join public.rule_activities a
    on (a.rule_set_version, a.category_id, a.id) = (k.rule_set_version, k.category_id, k.activity_id)
  join public.rule_categories c
    on (c.rule_set_version, c.id) = (k.rule_set_version, k.category_id)
  where k.rule_set_version = rule_version
    and (k.category_id, k.activity_id, k.id) = (category, activity, criteria)
    and not (k.retired or a.retired or c.retired);
  if not found then
    perform public.refuse('rule_not_active');
  end if;

  -- NaN and infinity sort above every number, so the upper limits refuse them.
  if (rule.point_type = 'perUnit'
      and (units is null or units < rule.min_units or units > 1000000000 or units <> trunc(units)))
     or (rule.point_type <> 'perUnit' and units is not null) then
    perform public.refuse('bad_units');
  end if;

  if event_name is null or btrim(event_name) = '' then
    perform public.refuse('bad_event_name');
  end if;
  if claimed is not null and (claimed < 0 or claimed > 1000 or claimed <> round(claimed, 1)) then
    perform public.refuse('bad_claimed_points');
  end if;

  if supersedes is not null and (
       supersedes = submission
       or not exists (
         select 1 from public.submissions s
         where s.id = supersedes
           and (s.student_id, s.category_id, s.activity_id) = (student, category, activity))
       or not exists (
         select 1 from public.rule_activities a
         where a.rule_set_version = rule_version
           and (a.category_id, a.id) = (category, activity) and a.stages)) then
    perform public.refuse('bad_supersedes');
  end if;

  if starts_at is null or not isfinite(starts_at) then
    perform public.refuse('bad_dates');
  end if;
  day := (starts_at at time zone 'Asia/Kolkata')::date;
  if ends_on < day then
    perform public.refuse('bad_dates');
  end if;
  if starts_at > now() or ends_on > today then
    perform public.refuse('event_in_future');
  end if;
  if not exists (select 1 from public.academic_years y where day between y.starts_on and y.ends_on) then
    perform public.refuse('outside_academic_years');
  end if;
  if public.year_is_locked(student, day) then
    perform public.refuse('year_locked');
  end if;

  if coalesce(public.points_ceiling(rule_version, category, activity, criteria, units), 0) <= 0 then
    perform public.refuse('no_points_possible');
  end if;
end $$;

-- Turns the app's file list, [{"id": ..., "kind": ..., "name": ...}], into the
-- rows for submission_files. Size and type are read from storage. "kept" means
-- the file is already a current file of this submission: for those the app may
-- send the id alone.
create or replace function public.read_submission_files(student uuid, submission uuid, files jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  item jsonb;
  file_id uuid;
  file_kind text;
  file_name text;
  path text;
  stored jsonb;
  size numeric;
  mime text;
  old record;
  result jsonb := '[]';
  seen uuid[] := '{}';
begin
  if files is null or jsonb_typeof(files) <> 'array' then
    perform public.refuse('bad_files');
  end if;
  -- One certificate and five others at most.
  if jsonb_array_length(files) > 6 then
    perform public.refuse('too_many_files');
  end if;

  for item in select value from jsonb_array_elements(files) loop
    if jsonb_typeof(item) <> 'object'
       or coalesce(item ->> 'id', '') !~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then
      perform public.refuse('bad_files');
    end if;
    file_id := (item ->> 'id')::uuid;
    if file_id = any (seen) then
      perform public.refuse('bad_files');
    end if;
    seen := seen || file_id;
    file_kind := item ->> 'kind';
    file_name := btrim(item ->> 'name');

    select f.kind, f.submission_id, f.replaced_at into old
    from public.submission_files f where f.id = file_id;

    if found then
      if old.submission_id <> submission or old.replaced_at is not null then
        perform public.refuse('file_already_used');
      end if;
      if file_kind is not null and file_kind <> old.kind then
        perform public.refuse('bad_files');
      end if;
      result := result || jsonb_build_object('id', file_id, 'kind', old.kind, 'kept', true);
    else
      if file_kind is null or file_kind not in ('certificate', 'photo', 'other')
         or file_name is null or file_name = '' then
        perform public.refuse('bad_files');
      end if;
      path := concat_ws('/', student, submission, file_id);
      select o.metadata into stored
      from storage.objects o
      where o.bucket_id = 'submission-files' and o.name = path;
      if not found then
        perform public.refuse('file_missing');
      end if;
      if jsonb_typeof(stored -> 'size') is distinct from 'number'
         or jsonb_typeof(stored -> 'mimetype') is distinct from 'string' then
        perform public.refuse('file_invalid');
      end if;
      size := (stored ->> 'size')::numeric;
      mime := stored ->> 'mimetype';
      if size < 1 or size > 2097152 or size <> trunc(size)
         or mime not in ('application/pdf', 'image/jpeg', 'image/png') then
        perform public.refuse('file_invalid');
      end if;
      result := result || jsonb_build_object(
        'id', file_id, 'kind', file_kind, 'kept', false,
        'path', path, 'name', file_name, 'mime', mime, 'size', size);
    end if;
  end loop;

  if (select count(*) from jsonb_array_elements(result) f where f ->> 'kind' = 'certificate') <> 1 then
    perform public.refuse('certificate_needed');
  end if;
  if jsonb_array_length(result) > 6 then
    perform public.refuse('too_many_files');
  end if;
  return result;
end $$;

-- Which of the student's submissions should move between pending and on_hold,
-- if the list were saved as it is. Locked days are left alone.
--   pending  -> on_hold  it would gain nothing, and a cap is the reason
--   on_hold  -> pending  it would gain points again
create or replace function public.hold_changes(rule_version integer, student uuid, list public.submissions[])
returns table (submission_id uuid, new_status text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  one record;
  result record;
begin
  for one in
    select s.id, s.status, s.event_starts_at
    from unnest(list) s
    where s.status in ('pending', 'on_hold')
    order by s.created_at, s.id
  loop
    continue when public.year_is_locked(student, (one.event_starts_at at time zone 'Asia/Kolkata')::date);
    select g.gain, g.capped into result from public.points_gain(rule_version, list, one.id) g;
    if one.status = 'pending' and result.capped then
      submission_id := one.id;
      new_status := 'on_hold';
      return next;
    elsif one.status = 'on_hold' and result.gain > 0 then
      submission_id := one.id;
      new_status := 'pending';
      return next;
    end if;
  end loop;
end $$;

-- The on-hold step. Returns what moved: [{"id", "status", "version"}].
create or replace function public.reconcile_on_hold(student uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  change record;
  new_version integer;
  moved jsonb := '[]';
begin
  perform public.lock_student(student);
  if not exists (
    select 1 from public.submissions s
    where s.student_id = student and s.status in ('pending', 'on_hold')
  ) then
    return moved;
  end if;

  for change in
    select c.submission_id, c.new_status
    from public.hold_changes(
      public.student_rule_version(student), student, public.student_submissions(student)) c
  loop
    update public.submissions s
      set status = change.new_status,
          decision_note = case when change.new_status = 'on_hold'
                            then 'On hold: the points limit for this activity is already reached.' end
      where s.id = change.submission_id
      returning s.version into new_version;
    moved := moved || jsonb_build_object(
      'id', change.submission_id, 'status', change.new_status, 'version', new_version);
  end loop;
  return moved;
end $$;

-- Who may decide, and the locks. Returns the submission as it is now.
-- A person who may not decide gets the same answer as for an unknown id.
create or replace function public.lock_for_decision(submission uuid)
returns public.submissions
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := public.current_person_id();
  student uuid;
  found_row public.submissions;
begin
  if me is null or not public.has_role('proctor') then
    perform public.refuse('not_allowed');
  end if;

  select s.student_id into student from public.submissions s where s.id = submission;
  if student is null then
    perform public.refuse('submission_not_found');
  end if;
  if student = me then
    perform public.refuse('own_submission');
  end if;
  if student <> all (public.my_student_ids()) then
    perform public.refuse('submission_not_found');
  end if;

  perform public.lock_student(student);
  -- Checked again after the wait, and held so that it cannot be closed until
  -- this decision is saved.
  perform 1 from public.proctor_assignments a
  where a.student_id = student and a.proctor_id = me and a.ends_at is null
  for share;
  if not found then
    perform public.refuse('submission_not_found');
  end if;

  select * into found_row from public.submissions s where s.id = submission for update;
  return found_row;
end $$;

-- Can these points be awarded to this submission? Returns the ceiling and the
-- point type.
create or replace function public.check_award(
  one public.submissions, points numeric, out ceiling numeric, out point_type text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  rule_version integer := public.student_rule_version((one).student_id);
  rule record;
begin
  -- Retired rows count: an existing submission can still be decided.
  select k.point_type, k.step, k.award_mode into rule
  from public.rule_criteria k
  where k.rule_set_version = rule_version
    and (k.category_id, k.activity_id, k.id) = ((one).category_id, (one).activity_id, (one).criteria_id);
  ceiling := public.points_ceiling(
    rule_version, (one).category_id, (one).activity_id, (one).criteria_id, (one).units);
  if rule.step is null or coalesce(ceiling, 0) <= 0 then
    perform public.refuse('no_points_possible');
  end if;
  point_type := rule.point_type;

  if points is null or points <= 0 or points > 1000 or mod(points, rule.step) <> 0 then
    perform public.refuse('bad_points');
  end if;
  if points > ceiling then
    perform public.refuse('points_above_ceiling');
  end if;
  if rule.award_mode = 'fixed' and points <> ceiling then
    perform public.refuse('points_fixed');
  end if;
end $$;

-- ---------------------------------------------------------------
-- Student
-- ---------------------------------------------------------------

-- p_id is chosen by the app, and the files are uploaded to
-- <own person id>/<p_id>/<file id> before this is called. Sending the same id
-- again returns the saved submission and changes nothing.
create or replace function public.submit_submission(
  p_id uuid,
  p_category_id text,
  p_activity_id text,
  p_criteria_id text,
  p_event_name text,
  p_event_starts_at timestamptz,
  p_files jsonb,
  p_event_ends_on date default null,
  p_units numeric default null,
  p_claimed_points numeric default null,
  p_supersedes_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := public.acting_student();
  saved public.submissions;
  draft public.submissions;
  files jsonb;
  capped boolean;
begin
  if p_id is null then
    perform public.refuse('id_not_usable');
  end if;
  perform public.lock_student(me);

  select * into saved from public.submissions s where s.id = p_id;
  if found then
    -- Says nothing about whose it is.
    if saved.student_id <> me then
      perform public.refuse('id_not_usable');
    end if;
    return jsonb_build_object('result', 'already_saved', 'submission', to_jsonb(saved));
  end if;

  perform public.check_submission_details(
    me, p_id, p_category_id, p_activity_id, p_criteria_id, p_event_name, p_event_starts_at,
    p_event_ends_on, p_units, p_claimed_points, p_supersedes_id);
  files := public.read_submission_files(me, p_id, p_files);

  draft := jsonb_populate_record(null::public.submissions, jsonb_build_object(
    'id', p_id, 'student_id', me, 'category_id', p_category_id, 'activity_id', p_activity_id,
    'criteria_id', p_criteria_id, 'supersedes_id', p_supersedes_id, 'event_name', btrim(p_event_name),
    'event_starts_at', p_event_starts_at, 'event_ends_on', p_event_ends_on, 'units', p_units,
    'claimed_points', p_claimed_points, 'status', 'pending', 'flags', '{}'::jsonb, 'version', 1,
    'created_at', now(), 'updated_at', now()));
  select g.capped into capped
  from public.points_gain(
    public.student_rule_version(me), public.student_submissions(me) || draft, p_id) g;
  if capped then
    draft.status := 'on_hold';
    draft.decision_note := 'On hold: the points limit for this activity is already reached.';
  end if;

  begin
    insert into public.submissions select (draft).*;
  exception when unique_violation then
    -- Somebody else saved this id a moment ago.
    perform public.refuse('id_not_usable');
  end;
  insert into public.submission_files (id, submission_id, kind, storage_path, original_name, mime_type, size_bytes)
    select (f ->> 'id')::uuid, p_id, f ->> 'kind', f ->> 'path', f ->> 'name', f ->> 'mime',
           (f ->> 'size')::numeric::integer
    from jsonb_array_elements(files) f;

  select * into saved from public.submissions s where s.id = p_id;
  return jsonb_build_object('result', 'ok', 'submission', to_jsonb(saved));
end $$;

-- A rejected submission, sent again. The details replace the old ones, so send
-- all of them. p_files is the full new list; null keeps the files.
create or replace function public.resend_submission(
  p_id uuid,
  p_version integer,
  p_category_id text,
  p_activity_id text,
  p_criteria_id text,
  p_event_name text,
  p_event_starts_at timestamptz,
  p_event_ends_on date default null,
  p_units numeric default null,
  p_claimed_points numeric default null,
  p_supersedes_id uuid default null,
  p_files jsonb default null,
  p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := public.acting_student();
  old_row public.submissions;
  draft public.submissions;
  files jsonb;
  new_note text := nullif(btrim(p_note), '');
  changed boolean;
  capped boolean;
begin
  if not exists (select 1 from public.submissions s where s.id = p_id and s.student_id = me) then
    perform public.refuse('submission_not_found');
  end if;
  perform public.lock_student(me);
  select * into old_row from public.submissions s where s.id = p_id for update;

  if old_row.version is distinct from p_version then
    return jsonb_build_object('result', 'conflict', 'status', old_row.status, 'version', old_row.version);
  end if;
  if old_row.status <> 'rejected' then
    perform public.refuse('status_not_allowed');
  end if;
  -- The new date is checked with the other details.
  if public.year_is_locked(me, (old_row.event_starts_at at time zone 'Asia/Kolkata')::date) then
    perform public.refuse('year_locked');
  end if;

  -- Another stage points at this one. Moving it, or its own link, would split
  -- the chain and let two stages of the same work count.
  if (p_category_id, p_activity_id, p_supersedes_id)
       is distinct from (old_row.category_id, old_row.activity_id, old_row.supersedes_id)
     and exists (select 1 from public.submissions s where s.supersedes_id = p_id) then
    perform public.refuse('stage_in_use');
  end if;

  perform public.check_submission_details(
    me, p_id, p_category_id, p_activity_id, p_criteria_id, p_event_name, p_event_starts_at,
    p_event_ends_on, p_units, p_claimed_points, p_supersedes_id);
  if p_files is not null then
    files := public.read_submission_files(me, p_id, p_files);
  end if;

  changed :=
    (p_category_id, p_activity_id, p_criteria_id, btrim(p_event_name), p_event_starts_at,
     p_event_ends_on, p_units, p_claimed_points, p_supersedes_id)
    is distinct from
    (old_row.category_id, old_row.activity_id, old_row.criteria_id, old_row.event_name, old_row.event_starts_at,
     old_row.event_ends_on, old_row.units, old_row.claimed_points, old_row.supersedes_id)
    or coalesce((
      select exists (select 1 from jsonb_array_elements(files) f where not (f ->> 'kept')::boolean)
        or (select count(*) from jsonb_array_elements(files))
           <> (select count(*) from public.submission_files x
               where x.submission_id = p_id and x.replaced_at is null)
      where files is not null), false);
  if not changed and new_note is null then
    perform public.refuse('nothing_changed');
  end if;

  draft := jsonb_populate_record(old_row, jsonb_build_object(
    'category_id', p_category_id, 'activity_id', p_activity_id, 'criteria_id', p_criteria_id,
    'supersedes_id', p_supersedes_id, 'event_name', btrim(p_event_name),
    'event_starts_at', p_event_starts_at, 'event_ends_on', p_event_ends_on, 'units', p_units,
    'claimed_points', p_claimed_points, 'status', 'pending'));
  select g.capped into capped
  from public.points_gain(
    public.student_rule_version(me),
    (select array_agg(case when s.id = p_id then draft else s end)
     from unnest(public.student_submissions(me)) s),
    p_id) g;

  update public.submissions
    set category_id = p_category_id,
        activity_id = p_activity_id,
        criteria_id = p_criteria_id,
        supersedes_id = p_supersedes_id,
        event_name = btrim(p_event_name),
        event_starts_at = p_event_starts_at,
        event_ends_on = p_event_ends_on,
        units = p_units,
        claimed_points = p_claimed_points,
        status = case when capped then 'on_hold' else 'pending' end,
        decision_note = case when capped
                          then 'On hold: the points limit for this activity is already reached.' end,
        rejection_reason = null,
        reviewer_id = null,
        reviewed_at = null,
        student_note = new_note
    where id = p_id;

  if files is not null then
    -- clock_timestamp(): this transaction may have started before the one
    -- that added the file.
    update public.submission_files x
      set replaced_at = clock_timestamp()
      where x.submission_id = p_id and x.replaced_at is null
        and x.id not in (select (f ->> 'id')::uuid from jsonb_array_elements(files) f);
    insert into public.submission_files (id, submission_id, kind, storage_path, original_name, mime_type, size_bytes)
      select (f ->> 'id')::uuid, p_id, f ->> 'kind', f ->> 'path', f ->> 'name', f ->> 'mime',
             (f ->> 'size')::numeric::integer
      from jsonb_array_elements(files) f
      where not (f ->> 'kept')::boolean;
  end if;

  select * into draft from public.submissions s where s.id = p_id;
  return jsonb_build_object('result', 'ok', 'submission', to_jsonb(draft));
end $$;

create or replace function public.withdraw_submission(p_id uuid, p_version integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := public.acting_student();
  old_row public.submissions;
  new_row public.submissions;
begin
  if not exists (select 1 from public.submissions s where s.id = p_id and s.student_id = me) then
    perform public.refuse('submission_not_found');
  end if;
  perform public.lock_student(me);
  select * into old_row from public.submissions s where s.id = p_id for update;

  if old_row.version is distinct from p_version then
    return jsonb_build_object('result', 'conflict', 'status', old_row.status, 'version', old_row.version);
  end if;
  if old_row.status not in ('pending', 'on_hold', 'rejected') then
    perform public.refuse('status_not_allowed');
  end if;
  if public.year_is_locked(me, (old_row.event_starts_at at time zone 'Asia/Kolkata')::date) then
    perform public.refuse('year_locked');
  end if;

  update public.submissions
    set status = 'withdrawn', decision_note = null, rejection_reason = null,
        reviewer_id = null, reviewed_at = null
    where id = p_id
    returning * into new_row;
  return jsonb_build_object('result', 'ok', 'submission', to_jsonb(new_row));
end $$;

-- ---------------------------------------------------------------
-- Proctor
-- ---------------------------------------------------------------

-- What approving with these points would do. Changes nothing and takes no
-- locks, so the answer can be out of date a moment later.
create or replace function public.preview_approval(p_id uuid, p_points numeric)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  me uuid := public.current_person_id();
  one public.submissions;
  rule_version integer;
  list public.submissions[];
  after public.submissions[];
begin
  if me is null or not public.has_role('proctor') then
    perform public.refuse('not_allowed');
  end if;
  select * into one from public.submissions s where s.id = p_id;
  if not found then
    perform public.refuse('submission_not_found');
  end if;
  if one.student_id = me then
    perform public.refuse('own_submission');
  end if;
  if one.student_id <> all (public.my_student_ids()) then
    perform public.refuse('submission_not_found');
  end if;
  if one.status not in ('pending', 'approved', 'rejected') then
    perform public.refuse('status_not_allowed');
  end if;
  if public.year_is_locked(one.student_id, (one.event_starts_at at time zone 'Asia/Kolkata')::date) then
    perform public.refuse('year_locked');
  end if;
  if not exists (select 1 from public.submission_files f
                 where f.submission_id = p_id and f.kind = 'certificate' and f.replaced_at is null) then
    perform public.refuse('no_certificate');
  end if;
  perform public.check_award(one, p_points);

  rule_version := public.student_rule_version(one.student_id);
  list := public.student_submissions(one.student_id);
  select array_agg(
    case when s.id = p_id then
      jsonb_populate_record(s, jsonb_build_object('status', 'approved', 'awarded_points', p_points))
    else s end) into after
  from unnest(list) s;

  return jsonb_build_object(
    'result', 'ok',
    'version', one.version,
    'total', (select coalesce(sum(r.counted), 0) from public.points_results(rule_version, list) r),
    'new_total', (select coalesce(sum(r.counted), 0) from public.points_results(rule_version, after) r),
    'would_hold', (
      select coalesce(jsonb_agg(c.submission_id), '[]')
      from public.hold_changes(rule_version, one.student_id, after) c where c.new_status = 'on_hold'),
    'would_return', (
      select coalesce(jsonb_agg(c.submission_id), '[]')
      from public.hold_changes(rule_version, one.student_id, after) c where c.new_status = 'pending'));
end $$;

-- Approves a pending submission, or changes an earlier decision.
create or replace function public.approve_submission(
  p_id uuid, p_version integer, p_points numeric, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  old_row public.submissions := public.lock_for_decision(p_id);
  new_row public.submissions;
  award record;
  new_note text := nullif(btrim(p_note), '');
  moved jsonb;
begin
  if old_row.version is distinct from p_version then
    return jsonb_build_object('result', 'conflict', 'status', old_row.status, 'version', old_row.version);
  end if;
  if old_row.status not in ('pending', 'approved', 'rejected') then
    perform public.refuse('status_not_allowed');
  end if;
  if public.year_is_locked(old_row.student_id, (old_row.event_starts_at at time zone 'Asia/Kolkata')::date) then
    perform public.refuse('year_locked');
  end if;
  if not exists (select 1 from public.submission_files f
                 where f.submission_id = p_id and f.kind = 'certificate' and f.replaced_at is null) then
    perform public.refuse('no_certificate');
  end if;

  select * into award from public.check_award(old_row, p_points);
  -- A judged activity has no expected figure to be below. Taking points away
  -- from an approval always needs a reason.
  if new_note is null and (
       (p_points < award.ceiling and award.point_type <> 'assessed')
       or (old_row.status = 'approved' and p_points < old_row.awarded_points)) then
    perform public.refuse('note_needed');
  end if;

  update public.submissions
    set status = 'approved', awarded_points = p_points, decision_note = new_note,
        rejection_reason = null, reviewer_id = public.current_person_id(), reviewed_at = clock_timestamp()
    where id = p_id
    returning * into new_row;
  moved := public.reconcile_on_hold(new_row.student_id);
  return jsonb_build_object('result', 'ok', 'submission', to_jsonb(new_row), 'moved', moved);
end $$;

-- Rejects a pending submission, or turns an approval into a rejection.
create or replace function public.reject_submission(
  p_id uuid, p_version integer, p_reason text, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  old_row public.submissions := public.lock_for_decision(p_id);
  new_row public.submissions;
  new_note text := nullif(btrim(p_note), '');
  moved jsonb;
begin
  if old_row.version is distinct from p_version then
    return jsonb_build_object('result', 'conflict', 'status', old_row.status, 'version', old_row.version);
  end if;
  if old_row.status not in ('pending', 'approved') then
    perform public.refuse('status_not_allowed');
  end if;
  if public.year_is_locked(old_row.student_id, (old_row.event_starts_at at time zone 'Asia/Kolkata')::date) then
    perform public.refuse('year_locked');
  end if;
  if not exists (select 1 from public.rejection_reasons r where r.code = p_reason and r.active) then
    perform public.refuse('bad_reason');
  end if;
  if p_reason = 'other' and new_note is null then
    perform public.refuse('note_needed');
  end if;

  update public.submissions
    set status = 'rejected', rejection_reason = p_reason, decision_note = new_note,
        awarded_points = null, reviewer_id = public.current_person_id(), reviewed_at = clock_timestamp()
    where id = p_id
    returning * into new_row;
  moved := public.reconcile_on_hold(new_row.student_id);
  return jsonb_build_object('result', 'ok', 'submission', to_jsonb(new_row), 'moved', moved);
end $$;

-- ---------------------------------------------------------------
-- Rights. Older projects grant EXECUTE to these roles directly, so revoking
-- from public alone is not enough.
-- ---------------------------------------------------------------
revoke all on function public.refuse(text) from public, anon, authenticated, service_role;
revoke all on function public.lock_student(uuid) from public, anon, authenticated, service_role;
revoke all on function public.year_is_locked(uuid, date) from public, anon, authenticated, service_role;
revoke all on function public.acting_student() from public, anon, authenticated, service_role;
revoke all on function public.check_submission_details(uuid, uuid, text, text, text, text, timestamptz, date, numeric, numeric, uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.read_submission_files(uuid, uuid, jsonb) from public, anon, authenticated, service_role;
revoke all on function public.hold_changes(integer, uuid, public.submissions[])
  from public, anon, authenticated, service_role;
revoke all on function public.reconcile_on_hold(uuid) from public, anon, authenticated, service_role;
revoke all on function public.lock_for_decision(uuid) from public, anon, authenticated, service_role;
revoke all on function public.check_award(public.submissions, numeric) from public, anon, authenticated, service_role;

revoke all on function public.submit_submission(uuid, text, text, text, text, timestamptz, jsonb, date, numeric, numeric, uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.resend_submission(uuid, integer, text, text, text, text, timestamptz, date, numeric, numeric, uuid, jsonb, text)
  from public, anon, authenticated, service_role;
revoke all on function public.withdraw_submission(uuid, integer) from public, anon, authenticated, service_role;
revoke all on function public.preview_approval(uuid, numeric) from public, anon, authenticated, service_role;
revoke all on function public.approve_submission(uuid, integer, numeric, text) from public, anon, authenticated, service_role;
revoke all on function public.reject_submission(uuid, integer, text, text) from public, anon, authenticated, service_role;

grant execute on function public.submit_submission(uuid, text, text, text, text, timestamptz, jsonb, date, numeric, numeric, uuid)
  to authenticated;
grant execute on function public.resend_submission(uuid, integer, text, text, text, text, timestamptz, date, numeric, numeric, uuid, jsonb, text)
  to authenticated;
grant execute on function public.withdraw_submission(uuid, integer) to authenticated;
grant execute on function public.preview_approval(uuid, numeric) to authenticated;
grant execute on function public.approve_submission(uuid, integer, numeric, text) to authenticated;
grant execute on function public.reject_submission(uuid, integer, text, text) to authenticated;

commit;
