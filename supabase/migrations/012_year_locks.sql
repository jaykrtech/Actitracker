-- 012_year_locks.sql
-- V2-09: locking an academic year for one admission year, and the exceptions.
-- The check that refuses changes in a locked year is year_is_locked() in 011.
--
--   admin                        lock_year, unlock_year, open_exception,
--                                close_exception
--   the student, their proctor   date_is_locked
--
-- While a lock is in force, the dates of that academic year cannot change, nor
-- the admission year of a student with submissions in it. Because academic
-- years cannot overlap (005), no new or changed year can then take a
-- submission out of the lock.
--
-- Locking and unlocking a year take every student of the batch in id order,
-- before any submission. So a running decision finishes first and a later one
-- sees the result.
--
-- One transaction: if anything fails, nothing is kept. Safe to run more than
-- once. Needs 011_decisions.sql.

begin;

-- ---------------------------------------------------------------
-- Internal
-- ---------------------------------------------------------------
create or replace function public.acting_admin()
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := public.current_person_id();
begin
  if me is null or not public.has_role('admin') then
    perform public.refuse('not_allowed');
  end if;
  return me;
end $$;

-- Holds still everything that a lock of this year and batch depends on.
create or replace function public.lock_batch(academic_year uuid, batch integer)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- No person can be added or changed until this ends.
  lock table public.people in share mode;
  perform 1 from public.academic_years y where y.id = academic_year for share;
  if not found then
    perform public.refuse('year_not_found');
  end if;
  perform 1 from public.people p where p.admission_year = batch order by p.id for no key update;
end $$;

-- The students of a batch with an undecided submission in an academic year,
-- and how many such submissions they have.
create or replace function public.undecided_in_year(academic_year uuid, batch integer)
returns table (student_id uuid, submissions bigint)
language sql
security definer
set search_path = ''
as $$
  select s.student_id, count(*)
  from public.submissions s
  join public.people p on p.id = s.student_id and p.admission_year = batch
  join public.academic_years y
    on y.id = academic_year
   and (s.event_starts_at at time zone 'Asia/Kolkata')::date between y.starts_on and y.ends_on
  where s.status in ('pending', 'on_hold')
  group by s.student_id;
$$;

-- ---------------------------------------------------------------
-- A lock in force freezes what decides which submissions are inside it.
-- These apply to everybody, also in the SQL editor.
-- ---------------------------------------------------------------
create or replace function public.guard_locked_academic_year()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (select 1 from public.year_locks l where l.academic_year_id = old.id and l.unlocked_at is null) then
    perform public.refuse('year_locked');
  end if;
  return new;
end $$;

create or replace function public.guard_locked_admission_year()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1
    from public.year_locks l
    join public.academic_years y on y.id = l.academic_year_id
    join public.submissions s
      on s.student_id = old.id
     and (s.event_starts_at at time zone 'Asia/Kolkata')::date between y.starts_on and y.ends_on
    where l.admission_year = old.admission_year and l.unlocked_at is null
  ) then
    perform public.refuse('year_locked');
  end if;
  return new;
end $$;

drop trigger if exists academic_years_locked_dates on public.academic_years;
create trigger academic_years_locked_dates
  before update on public.academic_years
  for each row
  when ((old.starts_on, old.ends_on) is distinct from (new.starts_on, new.ends_on))
  execute function public.guard_locked_academic_year();

drop trigger if exists people_locked_admission_year on public.people;
create trigger people_locked_admission_year
  before update on public.people
  for each row
  when (old.admission_year is distinct from new.admission_year)
  execute function public.guard_locked_admission_year();

-- ---------------------------------------------------------------
-- Admin
-- ---------------------------------------------------------------
create or replace function public.lock_year(p_academic_year_id uuid, p_admission_year integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := public.acting_admin();
  lock_id uuid;
begin
  if p_admission_year is null or p_admission_year not between 2000 and 2100 then
    perform public.refuse('bad_admission_year');
  end if;
  perform public.lock_batch(p_academic_year_id, p_admission_year);

  -- The unique index on open locks also covers two admins at the same moment.
  insert into public.year_locks (academic_year_id, admission_year, locked_by)
    values (p_academic_year_id, p_admission_year, me)
    on conflict do nothing
    returning id into lock_id;
  if lock_id is null then
    perform public.refuse('already_locked');
  end if;

  return jsonb_build_object(
    'result', 'ok',
    'lock_id', lock_id,
    'undecided', (
      select coalesce(sum(u.submissions), 0)
      from public.undecided_in_year(p_academic_year_id, p_admission_year) u));
end $$;

-- Also brings the on-hold state up to date: the on-hold step skipped these
-- submissions while they were locked.
create or replace function public.unlock_year(p_academic_year_id uuid, p_admission_year integer, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := public.acting_admin();
  one record;
  moved jsonb := '[]';
begin
  if p_reason is null or btrim(p_reason) = '' then
    perform public.refuse('reason_needed');
  end if;
  perform public.lock_batch(p_academic_year_id, p_admission_year);

  update public.year_locks l
    set unlocked_by = me, unlocked_at = clock_timestamp(), unlock_reason = btrim(p_reason)
    where l.academic_year_id = p_academic_year_id and l.admission_year = p_admission_year
      and l.unlocked_at is null;
  if not found then
    perform public.refuse('not_locked');
  end if;

  for one in
    select u.student_id from public.undecided_in_year(p_academic_year_id, p_admission_year) u
    order by u.student_id
  loop
    moved := moved || public.reconcile_on_hold(one.student_id);
  end loop;
  return jsonb_build_object('result', 'ok', 'moved', moved);
end $$;

create or replace function public.open_exception(p_academic_year_id uuid, p_student_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := public.acting_admin();
  lock_id uuid;
begin
  if p_reason is null or btrim(p_reason) = '' then
    perform public.refuse('reason_needed');
  end if;
  if not exists (select 1 from public.people p where p.id = p_student_id) then
    perform public.refuse('student_not_found');
  end if;
  perform public.lock_student(p_student_id);

  select l.id into lock_id
  from public.year_locks l
  join public.people p on p.id = p_student_id and p.admission_year = l.admission_year
  where l.academic_year_id = p_academic_year_id and l.unlocked_at is null;
  if lock_id is null then
    perform public.refuse('not_locked');
  end if;

  insert into public.year_lock_exceptions (year_lock_id, student_id, reason, opened_by)
    values (lock_id, p_student_id, btrim(p_reason), me)
    on conflict do nothing;
  if not found then
    perform public.refuse('exception_open');
  end if;

  return jsonb_build_object('result', 'ok', 'moved', public.reconcile_on_hold(p_student_id));
end $$;

create or replace function public.close_exception(p_academic_year_id uuid, p_student_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := public.acting_admin();
begin
  -- So that a decision made under the exception is saved before it closes.
  perform public.lock_student(p_student_id);
  update public.year_lock_exceptions e
    set closed_by = me, closed_at = clock_timestamp()
    from public.year_locks l
    where l.id = e.year_lock_id and l.academic_year_id = p_academic_year_id and l.unlocked_at is null
      and e.student_id = p_student_id and e.closed_at is null;
  if not found then
    perform public.refuse('no_exception');
  end if;
  return jsonb_build_object('result', 'ok');
end $$;

-- ---------------------------------------------------------------
-- Is this date locked for this student? Says nothing about who or why.
-- ---------------------------------------------------------------
create or replace function public.date_is_locked(p_student_id uuid, p_date date)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := public.current_person_id();
begin
  if (p_student_id = me and public.has_role('student')
      or p_student_id = any (public.my_student_ids())) is not true then
    perform public.refuse('student_not_found');
  end if;
  if p_date is null then
    perform public.refuse('bad_dates');
  end if;
  return public.year_is_locked(p_student_id, p_date);
end $$;

-- ---------------------------------------------------------------
-- Rights. Older projects grant EXECUTE to these roles directly, so revoking
-- from public alone is not enough.
-- ---------------------------------------------------------------
revoke all on function public.acting_admin() from public, anon, authenticated, service_role;
revoke all on function public.lock_batch(uuid, integer) from public, anon, authenticated, service_role;
revoke all on function public.undecided_in_year(uuid, integer) from public, anon, authenticated, service_role;
revoke all on function public.guard_locked_academic_year() from public, anon, authenticated, service_role;
revoke all on function public.guard_locked_admission_year() from public, anon, authenticated, service_role;

revoke all on function public.lock_year(uuid, integer) from public, anon, authenticated, service_role;
revoke all on function public.unlock_year(uuid, integer, text) from public, anon, authenticated, service_role;
revoke all on function public.open_exception(uuid, uuid, text) from public, anon, authenticated, service_role;
revoke all on function public.close_exception(uuid, uuid) from public, anon, authenticated, service_role;
revoke all on function public.date_is_locked(uuid, date) from public, anon, authenticated, service_role;

grant execute on function public.lock_year(uuid, integer) to authenticated;
grant execute on function public.unlock_year(uuid, integer, text) to authenticated;
grant execute on function public.open_exception(uuid, uuid, text) to authenticated;
grant execute on function public.close_exception(uuid, uuid) to authenticated;
grant execute on function public.date_is_locked(uuid, date) to authenticated;

commit;
