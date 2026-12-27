-- 009_access.sql
-- V2-07: who may read what. Does not touch v1 (entries, entry-files).
--
-- The app may READ the v2 tables within the rules below. It gets no right to
-- insert, update, delete or truncate: every change will go through database
-- functions. Rules for stored files are in 010_storage.sql.
--
--                             student               proctor                admin
--   people                    own, own proctor      own, current students  all
--   user_roles                own                   own                    all
--   proctor_assignments       own                   own open ones          all
--   academic_years, rejection_reasons, rule_assignments: everybody registered
--   rules tables              published             published              all
--   submissions               own                   current students'      all
--   submission_files          own                   current students'      none
--   audit_log                 none                  none                   all but files
--   settings, year locks      none                  none                   all
--
-- Registered means: an active person with at least one role. Two roles give
-- the rows of both. Somebody who is only in public.people sees nothing.
--
-- A current student is one with an open assignment to a caller who also holds
-- the proctor role. The student may be deactivated.
--
-- "(select f())" in a policy makes the database call f() once per query. A
-- plain f() would run once per row.
--
-- One transaction: if anything fails, nothing is kept. Safe to run more than
-- once. Run it again after re-running 005, 006, 007 or 008.

begin;

-- ---------------------------------------------------------------
-- Questions about the caller, for the policies
-- SECURITY DEFINER: they read tables that have policies of their own, so
-- without it the policies would call each other in a circle. None of them
-- takes a person as an argument, so nobody can ask about somebody else.
-- current_person_id() is null for a deactivated or unknown person, and then
-- every answer below is false, null or empty.
-- ---------------------------------------------------------------
create or replace function public.has_role(wanted text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.user_roles r
    where r.person_id = (select public.current_person_id()) and r.role = wanted);
$$;

create or replace function public.is_registered()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.user_roles r
    where r.person_id = (select public.current_person_id()));
$$;

-- The caller's current students. Empty without the proctor role.
create or replace function public.my_student_ids()
returns uuid[]
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(array_agg(a.student_id), '{}')
  from public.proctor_assignments a
  where a.proctor_id = (select public.current_person_id())
    and a.ends_at is null
    and (select public.has_role('proctor'));
$$;

-- The caller's current proctor. Null if that person is deactivated or does
-- not hold the proctor role.
create or replace function public.my_proctor_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select a.proctor_id
  from public.proctor_assignments a
  join public.people p on p.id = a.proctor_id and p.active
  join public.user_roles r on r.person_id = p.id and r.role = 'proctor'
  where a.student_id = (select public.current_person_id())
    and a.ends_at is null
    and (select public.has_role('student'));
$$;

-- ---------------------------------------------------------------
-- One student's points: the results per submission, and the totals with
-- if_approved (docs/RULES.md, section 7). The functions in 008 stay closed.
-- Refusals are all the same, so they do not tell whether the student exists.
-- ---------------------------------------------------------------
create or replace function public.get_student_points(student uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  allowed boolean;
begin
  allowed := exists (
      select 1 from public.user_roles r where r.person_id = student and r.role = 'student')
    and ((student = public.current_person_id() and public.has_role('student'))
      or student = any (public.my_student_ids())
      or public.has_role('admin'));

  if allowed is not true then
    raise exception 'Student not found' using errcode = 'no_data_found';
  end if;

  return jsonb_build_object(
    'results', (
      select coalesce(jsonb_agg(to_jsonb(r) - 'position' order by r.position), '[]')
      from public.student_points_results(student) with ordinality
        as r(submission_id, raw, counted, excess, status, reasons, position)),
    'totals', public.student_points_totals(student));
end $$;

-- Older projects grant EXECUTE to these roles directly, so revoking from
-- public alone is not enough.
revoke all on function public.has_role(text) from public, anon, authenticated, service_role;
revoke all on function public.is_registered() from public, anon, authenticated, service_role;
revoke all on function public.my_student_ids() from public, anon, authenticated, service_role;
revoke all on function public.my_proctor_id() from public, anon, authenticated, service_role;
revoke all on function public.get_student_points(uuid) from public, anon, authenticated, service_role;

grant execute on function public.has_role(text) to authenticated;
grant execute on function public.is_registered() to authenticated;
grant execute on function public.my_student_ids() to authenticated;
grant execute on function public.my_proctor_id() to authenticated;
grant execute on function public.get_student_points(uuid) to authenticated;

-- ---------------------------------------------------------------
-- People, roles, assignments, years
-- ---------------------------------------------------------------
drop policy if exists people_read on public.people;
create policy people_read on public.people
  for select to authenticated
  using (
    (id = (select public.current_person_id()) and (select public.is_registered()))
    or id = (select public.my_proctor_id())
    or id = any ((select public.my_student_ids())::uuid[])
    or (select public.has_role('admin'))
  );

drop policy if exists user_roles_read on public.user_roles;
create policy user_roles_read on public.user_roles
  for select to authenticated
  using (
    person_id = (select public.current_person_id())
    or (select public.has_role('admin'))
  );

-- A student also sees their closed assignments. A proctor does not, so nothing
-- is left after a reassignment.
drop policy if exists proctor_assignments_read on public.proctor_assignments;
create policy proctor_assignments_read on public.proctor_assignments
  for select to authenticated
  using (
    (student_id = (select public.current_person_id()) and (select public.has_role('student')))
    or (proctor_id = (select public.current_person_id()) and ends_at is null
        and (select public.has_role('proctor')))
    or (select public.has_role('admin'))
  );

drop policy if exists academic_years_read on public.academic_years;
create policy academic_years_read on public.academic_years
  for select to authenticated
  using ((select public.is_registered()));

-- ---------------------------------------------------------------
-- Rules. Drafts are for admins only.
-- ---------------------------------------------------------------
drop policy if exists rule_sets_read on public.rule_sets;
create policy rule_sets_read on public.rule_sets
  for select to authenticated
  using (
    (status = 'published' and (select public.is_registered()))
    or (select public.has_role('admin'))
  );

-- The policy above also applies inside these subqueries: a row can be seen
-- when its rule set can be seen.
drop policy if exists rule_groups_read on public.rule_groups;
create policy rule_groups_read on public.rule_groups
  for select to authenticated
  using (rule_set_version in (select s.version from public.rule_sets s));

drop policy if exists rule_categories_read on public.rule_categories;
create policy rule_categories_read on public.rule_categories
  for select to authenticated
  using (rule_set_version in (select s.version from public.rule_sets s));

drop policy if exists rule_activities_read on public.rule_activities;
create policy rule_activities_read on public.rule_activities
  for select to authenticated
  using (rule_set_version in (select s.version from public.rule_sets s));

drop policy if exists rule_criteria_read on public.rule_criteria;
create policy rule_criteria_read on public.rule_criteria
  for select to authenticated
  using (rule_set_version in (select s.version from public.rule_sets s));

drop policy if exists rule_assignments_read on public.rule_assignments;
create policy rule_assignments_read on public.rule_assignments
  for select to authenticated
  using ((select public.is_registered()));

-- ---------------------------------------------------------------
-- Submissions and files
-- ---------------------------------------------------------------
drop policy if exists rejection_reasons_read on public.rejection_reasons;
create policy rejection_reasons_read on public.rejection_reasons
  for select to authenticated
  using ((select public.is_registered()));

drop policy if exists submissions_read on public.submissions;
create policy submissions_read on public.submissions
  for select to authenticated
  using (
    (student_id = (select public.current_person_id()) and (select public.has_role('student')))
    or student_id = any ((select public.my_student_ids())::uuid[])
    or (select public.has_role('admin'))
  );

-- Admins must never learn a storage path. The student is checked here again
-- because an admin can see every submission.
drop policy if exists submission_files_read on public.submission_files;
create policy submission_files_read on public.submission_files
  for select to authenticated
  using (
    submission_id in (
      select s.id from public.submissions s
      where (s.student_id = (select public.current_person_id()) and (select public.has_role('student')))
         or s.student_id = any ((select public.my_student_ids())::uuid[]))
  );

-- ---------------------------------------------------------------
-- Admin only
-- ---------------------------------------------------------------

-- Rows about submission_files contain storage paths. The tables are listed one
-- by one, so a table that is logged later stays hidden until it is added here.
drop policy if exists audit_log_read on public.audit_log;
create policy audit_log_read on public.audit_log
  for select to authenticated
  using (
    table_name in ('submissions', 'year_locks', 'year_lock_exceptions')
    and (select public.has_role('admin'))
  );

drop policy if exists settings_read on public.settings;
create policy settings_read on public.settings
  for select to authenticated
  using ((select public.has_role('admin')));

drop policy if exists year_locks_read on public.year_locks;
create policy year_locks_read on public.year_locks
  for select to authenticated
  using ((select public.has_role('admin')));

drop policy if exists year_lock_exceptions_read on public.year_lock_exceptions;
create policy year_lock_exceptions_read on public.year_lock_exceptions
  for select to authenticated
  using ((select public.has_role('admin')));

-- ---------------------------------------------------------------
-- Table rights: reading only
-- ---------------------------------------------------------------
revoke all on
  public.academic_years, public.people, public.user_roles, public.proctor_assignments,
  public.rule_sets, public.rule_groups, public.rule_categories, public.rule_activities,
  public.rule_criteria, public.rule_assignments,
  public.rejection_reasons, public.submissions, public.submission_files,
  public.audit_log, public.settings, public.year_locks, public.year_lock_exceptions
from anon, authenticated;

grant select on
  public.academic_years, public.people, public.user_roles, public.proctor_assignments,
  public.rule_sets, public.rule_groups, public.rule_categories, public.rule_activities,
  public.rule_criteria, public.rule_assignments,
  public.rejection_reasons, public.submissions, public.submission_files,
  public.audit_log, public.settings, public.year_locks, public.year_lock_exceptions
to authenticated;

commit;
