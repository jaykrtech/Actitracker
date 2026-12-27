-- 007_submissions.sql
-- V2-06: student submissions and their files, rejection reasons, the audit
-- log, settings and year locks. Does not touch v1 (entries, entry-files).
--
-- Not checked here, left to the functions that will write these tables:
--   V2-08: year locks, award ceiling and step, a reason for lowered points,
--          a current certificate, active rejection reasons, sensible dates.
--   V2-09: changes to academic_years dates or people.admission_year that would
--          move a submission out of a locked year.
--
-- Default deny: RLS is on and there are no policies or table grants yet.
-- Those arrive with the row level security migration (V2-07).
--
-- One transaction: if anything fails, nothing is kept. Safe to run more than
-- once, but the revokes below also remove grants added by LATER migrations:
-- if you re-run this file, re-run the later ones too.

begin;

-- ---------------------------------------------------------------
-- Rejection reasons. To stop using one, set active = false.
-- ---------------------------------------------------------------
create table if not exists public.rejection_reasons (
  code          text primary key
                  constraint rejection_reasons_code_format check (code ~ '^[a-z0-9_]+$'),
  label         text not null
                  constraint rejection_reasons_label_not_blank check (length(btrim(label)) > 0),
  active        boolean not null default true,
  display_order integer not null,

  -- Deferrable, so one statement can swap two positions.
  constraint rejection_reasons_order_key unique (display_order) deferrable
);

-- ---------------------------------------------------------------
-- Submissions
-- There is no proctor column: the open proctor assignment decides.
-- There is no academic year column: it follows from the date of
-- event_starts_at in Asia/Kolkata.
-- ---------------------------------------------------------------
create table if not exists public.submissions (
  id               uuid primary key default gen_random_uuid(),
  student_id       uuid not null references public.people(id) on delete restrict,

  -- Permanent ids from the rules tables. No rule version is stored, so there
  -- is no foreign key: guard_submission() checks them.
  category_id      text not null,
  activity_id      text not null,
  criteria_id      text not null,
  -- The earlier stage that this one replaces (docs/RULES.md, G7). If that row
  -- later moves to another activity, the points engine ignores the link.
  supersedes_id    uuid references public.submissions(id) on delete restrict
                     constraint submissions_supersedes_not_self check (supersedes_id <> id),

  event_name       text not null
                     constraint submissions_event_name_not_blank check (length(btrim(event_name)) > 0),
  event_starts_at  timestamptz not null
                     constraint submissions_event_start_finite check (isfinite(event_starts_at)),
  event_ends_on    date
                     constraint submissions_event_end_finite check (isfinite(event_ends_on)),

  -- numeric, because an integer column would silently round 1.5 to 2.
  -- The upper limits also refuse NaN, which sorts above every number.
  units            numeric
                     constraint submissions_units_whole
                     check (units > 0 and units <= 1000000000 and units = trunc(units)),
  -- What the student expects. Informational only.
  claimed_points   numeric
                     constraint submissions_claimed_points_range
                     check (claimed_points >= 0 and claimed_points <= 1000
                            and claimed_points = round(claimed_points, 1)),

  status           text not null default 'pending'
                     constraint submissions_status_known
                     check (status in ('pending', 'approved', 'rejected', 'on_hold', 'withdrawn')),
  awarded_points   numeric
                     constraint submissions_awarded_points_range
                     check (awarded_points > 0 and awarded_points <= 1000
                            and awarded_points = round(awarded_points, 1)),
  reviewer_id      uuid references public.people(id) on delete restrict,
  reviewed_at      timestamptz,
  rejection_reason text references public.rejection_reasons(code) on delete restrict,
  decision_note    text
                     constraint submissions_decision_note_not_blank check (length(btrim(decision_note)) > 0),

  flags            jsonb not null default '{}'
                     constraint submissions_flags_object check (jsonb_typeof(flags) = 'object'),
  -- Raised by every update and every file change, so a reviewer can tell that
  -- the row is no longer the one they looked at.
  version          integer not null default 1,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),

  constraint submissions_event_dates_in_order
    check (event_ends_on >= (event_starts_at at time zone 'Asia/Kolkata')::date),
  constraint submissions_reviewer_not_student
    check (reviewer_id <> student_id),
  constraint submissions_decision_fits_status check (
    case status
      when 'approved' then
        awarded_points is not null and reviewer_id is not null and reviewed_at is not null
        and rejection_reason is null
      when 'rejected' then
        rejection_reason is not null and reviewer_id is not null and reviewed_at is not null
        and awarded_points is null
        and (rejection_reason <> 'other' or decision_note is not null)
      else
        awarded_points is null and reviewer_id is null and reviewed_at is null
        and rejection_reason is null
        -- The note on an on_hold row says why it is on hold.
        and (status = 'on_hold' or decision_note is null)
    end
  )
);

create index if not exists submissions_student_status_idx
  on public.submissions (student_id, status);

-- ---------------------------------------------------------------
-- Files. To replace one, set replaced_at and add a new row.
-- ---------------------------------------------------------------
create table if not exists public.submission_files (
  id            uuid primary key default gen_random_uuid(),
  submission_id uuid not null references public.submissions(id) on delete restrict,
  kind          text not null
                  constraint submission_files_kind_known check (kind in ('certificate', 'photo', 'other')),
  -- <student_id>/<submission_id>/<file id>, checked by guard_submission_file().
  storage_path  text not null
                  constraint submission_files_storage_path_key unique,
  original_name text not null
                  constraint submission_files_original_name_not_blank check (length(btrim(original_name)) > 0),
  mime_type     text not null
                  constraint submission_files_mime_type_known
                  check (mime_type in ('application/pdf', 'image/jpeg', 'image/png')),
  size_bytes    integer not null
                  constraint submission_files_size_range check (size_bytes between 1 and 2097152),
  uploaded_at   timestamptz not null default now(),
  replaced_at   timestamptz,

  constraint submission_files_dates_in_order check (replaced_at >= uploaded_at)
);

create unique index if not exists submission_files_one_certificate_idx
  on public.submission_files (submission_id) where kind = 'certificate' and replaced_at is null;

create index if not exists submission_files_submission_id_idx
  on public.submission_files (submission_id);

-- ---------------------------------------------------------------
-- Audit log, written only by write_audit_log()
-- ---------------------------------------------------------------
create table if not exists public.audit_log (
  id         bigint generated always as identity primary key,
  logged_at  timestamptz not null default now(),
  -- Null when nobody is signed in, for example a change in the SQL editor.
  actor_id   uuid references public.people(id) on delete restrict,
  table_name text not null,
  row_id     uuid not null,
  action     text not null
               constraint audit_log_action_known check (action in ('insert', 'update')),
  old_row    jsonb,
  new_row    jsonb not null,

  constraint audit_log_old_row_fits_action check ((action = 'insert') = (old_row is null))
);

create index if not exists audit_log_row_idx on public.audit_log (table_name, row_id);

-- ---------------------------------------------------------------
-- Settings
-- ---------------------------------------------------------------
create table if not exists public.settings (
  key        text primary key
               constraint settings_key_format check (key ~ '^[a-z0-9_]+$'),
  value      jsonb not null,
  updated_at timestamptz not null default now()
);

-- set_updated_at() comes from migration 001.
drop trigger if exists settings_set_updated_at on public.settings;
create trigger settings_set_updated_at
  before update on public.settings
  for each row execute function public.set_updated_at();

-- ---------------------------------------------------------------
-- Year locks: one academic year for one admission year. The lock is open
-- (in force) while unlocked_at is null. Locking again adds a new row.
-- ---------------------------------------------------------------
create table if not exists public.year_locks (
  id               uuid primary key default gen_random_uuid(),
  academic_year_id uuid not null references public.academic_years(id) on delete restrict,
  admission_year   smallint not null
                     constraint year_locks_admission_year_range
                     check (admission_year between 2000 and 2100),
  locked_by        uuid not null references public.people(id) on delete restrict,
  locked_at        timestamptz not null default now(),
  unlocked_by      uuid references public.people(id) on delete restrict,
  unlocked_at      timestamptz,
  unlock_reason    text
                     constraint year_locks_unlock_reason_not_blank check (length(btrim(unlock_reason)) > 0),

  constraint year_locks_unlock_complete
    check (num_nulls(unlocked_by, unlocked_at, unlock_reason) in (0, 3)),
  constraint year_locks_dates_in_order check (unlocked_at >= locked_at)
);

create unique index if not exists year_locks_one_open_idx
  on public.year_locks (academic_year_id, admission_year) where unlocked_at is null;

-- Unlocks one student while the lock stays in force for everybody else.
create table if not exists public.year_lock_exceptions (
  id           uuid primary key default gen_random_uuid(),
  year_lock_id uuid not null references public.year_locks(id) on delete restrict,
  student_id   uuid not null references public.people(id) on delete restrict,
  reason       text not null
                 constraint year_lock_exceptions_reason_not_blank check (length(btrim(reason)) > 0),
  opened_by    uuid not null references public.people(id) on delete restrict,
  opened_at    timestamptz not null default now(),
  closed_by    uuid references public.people(id) on delete restrict,
  closed_at    timestamptz,

  constraint year_lock_exceptions_close_complete
    check (num_nulls(closed_by, closed_at) in (0, 2)),
  constraint year_lock_exceptions_dates_in_order check (closed_at >= opened_at)
);

create unique index if not exists year_lock_exceptions_one_open_idx
  on public.year_lock_exceptions (year_lock_id, student_id) where closed_at is null;

-- ---------------------------------------------------------------
-- Trigger functions
-- Those that read or write other tables are SECURITY DEFINER: the caller may
-- have no access to those tables, or an access rule may hide rows.
-- ---------------------------------------------------------------

-- For DELETE and TRUNCATE, and on the audit log also UPDATE.
create or replace function public.refuse_history_loss()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception '% on % is refused: its history is kept', tg_op, tg_table_name
    using errcode = 'check_violation', constraint = tg_table_name || '_keeps_history';
end $$;

-- For rows that are added open and may only be closed, once.
-- Arguments: the columns set when closing. The first is the closing time.
create or replace function public.guard_close_once()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  new_row jsonb := to_jsonb(new);
  old_row jsonb;
begin
  if tg_op = 'INSERT' then
    if new_row ->> tg_argv[0] is not null then
      raise exception 'A new row in % must have an empty %', tg_table_name, tg_argv[0]
        using errcode = 'check_violation', constraint = tg_table_name || '_starts_open';
    end if;
    return new;
  end if;

  old_row := to_jsonb(old);
  if old_row ->> tg_argv[0] is not null
     or new_row ->> tg_argv[0] is null
     or new_row - tg_argv <> old_row - tg_argv then
    raise exception 'A row in % cannot be changed, except to set % once', tg_table_name, tg_argv[0]
      using errcode = 'check_violation', constraint = tg_table_name || '_frozen';
  end if;
  return new;
end $$;

create or replace function public.guard_reason_code()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.code <> old.code then
    raise exception 'The code of a rejection reason is permanent: %', old.code
      using errcode = 'check_violation', constraint = 'rejection_reasons_code_permanent';
  end if;
  return new;
end $$;

create or replace function public.guard_submission()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  ids_changed boolean := true;
  units_changed boolean := true;
  link_changed boolean := true;
  rule_version integer;
  rule record;
begin
  if tg_op = 'INSERT' then
    -- on_hold: the category is already full, so no proctor needs to look yet.
    if new.status not in ('pending', 'on_hold') then
      raise exception 'A new submission must be pending or on_hold, not %', new.status
        using errcode = 'check_violation', constraint = 'submissions_starts_undecided';
    end if;
    new.version := 1;
  else
    if old.status = 'withdrawn' then
      raise exception 'Submission % is withdrawn and cannot be changed', old.id
        using errcode = 'check_violation', constraint = 'submissions_withdrawn_frozen';
    end if;
    if old.status = 'approved' and new.status = 'withdrawn' then
      raise exception 'Submission % is approved and cannot be withdrawn', old.id
        using errcode = 'check_violation', constraint = 'submissions_approved_not_withdrawn';
    end if;
    if (new.id, new.student_id, new.created_at)
       is distinct from (old.id, old.student_id, old.created_at) then
      raise exception 'The id, student and created_at of submission % cannot be changed', old.id
        using errcode = 'check_violation', constraint = 'submissions_identity_frozen';
    end if;
    new.version := old.version + 1;
    new.updated_at := now();

    ids_changed := (new.category_id, new.activity_id, new.criteria_id)
      is distinct from (old.category_id, old.activity_id, old.criteria_id);
    units_changed := new.units is distinct from old.units;
    link_changed := new.supersedes_id is distinct from old.supersedes_id;
  end if;

  -- Only when something relevant changed, so a submission whose criteria was
  -- retired later can still be decided.
  if not (ids_changed or units_changed or link_changed) then
    return new;
  end if;

  rule_version := public.rule_set_for_admission_year(
    (select p.admission_year from public.people p where p.id = new.student_id));

  if ids_changed or units_changed then
    select k.point_type, k.min_units into rule
    from public.rule_criteria k
    join public.rule_activities a
      on (a.rule_set_version, a.category_id, a.id) = (k.rule_set_version, k.category_id, k.activity_id)
    join public.rule_categories c
      on (c.rule_set_version, c.id) = (k.rule_set_version, k.category_id)
    where k.rule_set_version = rule_version
      and (k.category_id, k.activity_id, k.id) = (new.category_id, new.activity_id, new.criteria_id)
      and not (k.retired or a.retired or c.retired);

    if not found then
      raise exception '%/%/% is not an active criteria in the rules for this student',
        new.category_id, new.activity_id, new.criteria_id
        using errcode = 'check_violation', constraint = 'submissions_rule_active';
    end if;

    if rule.point_type = 'perUnit' then
      if new.units is null or new.units < rule.min_units then
        raise exception 'This criteria needs at least % units', rule.min_units
          using errcode = 'check_violation', constraint = 'submissions_units_fit_rule';
      end if;
    elsif new.units is not null then
      raise exception 'This criteria takes no units'
        using errcode = 'check_violation', constraint = 'submissions_units_fit_rule';
    end if;
  end if;

  -- An unknown supersedes_id is left to the foreign key.
  if new.supersedes_id is not null and (ids_changed or link_changed) then
    if exists (
         select 1 from public.submissions s
         where s.id = new.supersedes_id
           and (s.student_id, s.category_id, s.activity_id)
               is distinct from (new.student_id, new.category_id, new.activity_id))
       or not exists (
         select 1 from public.rule_activities a
         where a.rule_set_version = rule_version
           and (a.category_id, a.id) = (new.category_id, new.activity_id)
           and a.stages) then
      raise exception 'A submission can only replace an earlier stage by the same student in the same activity'
        using errcode = 'check_violation', constraint = 'submissions_supersedes_same_work';
    end if;
  end if;

  return new;
end $$;

-- Runs after guard_close_once (triggers fire in name order).
create or replace function public.guard_submission_file()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  parent record;
begin
  -- The lock makes a file change and a decision on the same submission wait
  -- for each other. Whoever comes second sees what the first one did.
  select s.student_id, s.status into parent
  from public.submissions s
  where s.id = new.submission_id
  for update;

  -- An unknown submission is left to the foreign key.
  if not found then
    return new;
  end if;

  if parent.status in ('approved', 'withdrawn') then
    raise exception 'Submission % is %: its files cannot be changed', new.submission_id, parent.status
      using errcode = 'check_violation', constraint = 'submission_files_submission_open';
  end if;

  if new.storage_path is distinct from
     concat_ws('/', parent.student_id, new.submission_id, new.id) then
    raise exception 'The storage path must be <student id>/<submission id>/<file id>'
      using errcode = 'check_violation', constraint = 'submission_files_path_matches';
  end if;

  -- guard_submission() raises the version.
  update public.submissions set updated_at = now() where id = new.submission_id;
  return new;
end $$;

create or replace function public.guard_year_lock_exception()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  parent record;
begin
  -- The lock makes this wait for an unlock that is happening right now.
  select l.admission_year, l.unlocked_at into parent
  from public.year_locks l
  where l.id = new.year_lock_id
  for update;

  -- An unknown lock or student is left to the foreign key.
  if not found then
    return new;
  end if;

  if parent.unlocked_at is not null then
    raise exception 'Year lock % is no longer in force', new.year_lock_id
      using errcode = 'check_violation', constraint = 'year_lock_exceptions_lock_open';
  end if;

  if exists (
    select 1 from public.people p
    where p.id = new.student_id and p.admission_year is distinct from parent.admission_year
  ) then
    raise exception 'The student does not belong to admission year %', parent.admission_year
      using errcode = 'check_violation', constraint = 'year_lock_exceptions_same_admission_year';
  end if;
  return new;
end $$;

create or replace function public.write_audit_log()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.audit_log (actor_id, table_name, row_id, action, old_row, new_row)
  values (
    public.current_person_id(), tg_table_name, new.id, lower(tg_op),
    case when tg_op = 'UPDATE' then to_jsonb(old) end, to_jsonb(new));
  return null;
end $$;

-- ---------------------------------------------------------------
-- Triggers
-- ---------------------------------------------------------------
drop trigger if exists rejection_reasons_guard on public.rejection_reasons;
create trigger rejection_reasons_guard
  before update on public.rejection_reasons
  for each row execute function public.guard_reason_code();

drop trigger if exists rejection_reasons_keep on public.rejection_reasons;
create trigger rejection_reasons_keep
  before delete or truncate on public.rejection_reasons
  for each statement execute function public.refuse_history_loss();

drop trigger if exists submissions_guard on public.submissions;
create trigger submissions_guard
  before insert or update on public.submissions
  for each row execute function public.guard_submission();

drop trigger if exists submissions_keep on public.submissions;
create trigger submissions_keep
  before delete or truncate on public.submissions
  for each statement execute function public.refuse_history_loss();

drop trigger if exists submissions_audit on public.submissions;
create trigger submissions_audit
  after insert or update on public.submissions
  for each row execute function public.write_audit_log();

drop trigger if exists submission_files_close_once on public.submission_files;
create trigger submission_files_close_once
  before insert or update on public.submission_files
  for each row execute function public.guard_close_once('replaced_at');

drop trigger if exists submission_files_guard on public.submission_files;
create trigger submission_files_guard
  before insert or update on public.submission_files
  for each row execute function public.guard_submission_file();

drop trigger if exists submission_files_keep on public.submission_files;
create trigger submission_files_keep
  before delete or truncate on public.submission_files
  for each statement execute function public.refuse_history_loss();

drop trigger if exists submission_files_audit on public.submission_files;
create trigger submission_files_audit
  after insert or update on public.submission_files
  for each row execute function public.write_audit_log();

drop trigger if exists audit_log_keep on public.audit_log;
create trigger audit_log_keep
  before update or delete or truncate on public.audit_log
  for each statement execute function public.refuse_history_loss();

drop trigger if exists year_locks_close_once on public.year_locks;
create trigger year_locks_close_once
  before insert or update on public.year_locks
  for each row execute function public.guard_close_once('unlocked_at', 'unlocked_by', 'unlock_reason');

drop trigger if exists year_locks_keep on public.year_locks;
create trigger year_locks_keep
  before delete or truncate on public.year_locks
  for each statement execute function public.refuse_history_loss();

drop trigger if exists year_locks_audit on public.year_locks;
create trigger year_locks_audit
  after insert or update on public.year_locks
  for each row execute function public.write_audit_log();

drop trigger if exists year_lock_exceptions_close_once on public.year_lock_exceptions;
create trigger year_lock_exceptions_close_once
  before insert or update on public.year_lock_exceptions
  for each row execute function public.guard_close_once('closed_at', 'closed_by');

drop trigger if exists year_lock_exceptions_guard on public.year_lock_exceptions;
create trigger year_lock_exceptions_guard
  before insert on public.year_lock_exceptions
  for each row execute function public.guard_year_lock_exception();

drop trigger if exists year_lock_exceptions_keep on public.year_lock_exceptions;
create trigger year_lock_exceptions_keep
  before delete or truncate on public.year_lock_exceptions
  for each statement execute function public.refuse_history_loss();

drop trigger if exists year_lock_exceptions_audit on public.year_lock_exceptions;
create trigger year_lock_exceptions_audit
  after insert or update on public.year_lock_exceptions
  for each row execute function public.write_audit_log();

-- ---------------------------------------------------------------
-- Lock the functions and tables
-- Older projects grant to these roles directly, so revoking from public
-- alone is not enough.
-- ---------------------------------------------------------------
revoke all on function public.refuse_history_loss() from public, anon, authenticated, service_role;
revoke all on function public.guard_close_once() from public, anon, authenticated, service_role;
revoke all on function public.guard_reason_code() from public, anon, authenticated, service_role;
revoke all on function public.guard_submission() from public, anon, authenticated, service_role;
revoke all on function public.guard_submission_file() from public, anon, authenticated, service_role;
revoke all on function public.guard_year_lock_exception() from public, anon, authenticated, service_role;
revoke all on function public.write_audit_log() from public, anon, authenticated, service_role;

alter table public.rejection_reasons enable row level security;
alter table public.submissions enable row level security;
alter table public.submission_files enable row level security;
alter table public.audit_log enable row level security;
alter table public.settings enable row level security;
alter table public.year_locks enable row level security;
alter table public.year_lock_exceptions enable row level security;

revoke all on public.rejection_reasons from anon, authenticated;
revoke all on public.submissions from anon, authenticated;
revoke all on public.submission_files from anon, authenticated;
revoke all on public.audit_log from anon, authenticated;
revoke all on public.settings from anon, authenticated;
revoke all on public.year_locks from anon, authenticated;
revoke all on public.year_lock_exceptions from anon, authenticated;

-- The server key skips RLS. It must not be able to write false log rows.
revoke insert, update, delete, truncate, references, trigger on public.audit_log from service_role;
revoke all on sequence public.audit_log_id_seq from anon, authenticated, service_role;

-- ---------------------------------------------------------------
-- Seeds. Existing rows are left alone, so edited values survive a re-run.
-- ---------------------------------------------------------------
insert into public.rejection_reasons (code, label, display_order) values
  ('name_mismatch', 'Name does not match', 1),
  ('wrong_certificate', 'Wrong certificate', 2),
  ('date_mismatch', 'Date does not match', 3),
  ('unreadable', 'File cannot be read', 4),
  -- The code "other" is used in submissions_decision_fits_status: it needs a note.
  ('other', 'Other', 5)
on conflict (code) do nothing;

-- A proctor gets a digest when this many submissions wait, or when the oldest
-- has waited this many days.
insert into public.settings (key, value) values
  ('proctor_digest_pending_count', '5'),
  ('proctor_digest_oldest_days', '3')
on conflict (key) do nothing;

commit;
