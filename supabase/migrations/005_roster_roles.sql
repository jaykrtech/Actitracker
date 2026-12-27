-- 005_roster_roles.sql
-- V2-05: academic years, people (class and staff list), roles, proctor
-- assignments, and the functions that say who is signed in.
--
-- Default deny: RLS is on and there are no policies or table grants yet.
-- Those arrive with the row level security migration (V2-07).
--
-- Safe to run more than once. But the revokes below also remove grants added
-- by LATER migrations: if you re-run this file, re-run the later ones too.
--
-- Identity comes from the email claim in the token, so the sign-in provider
-- must prove the address. Keep the email/password provider switched off.
--
-- People are deactivated (active = false), never deleted: every foreign key
-- is ON DELETE RESTRICT, so history cannot disappear.

begin;

-- ---------------------------------------------------------------
-- Academic years (dates are data; both end dates belong to the year)
-- ---------------------------------------------------------------
create table if not exists public.academic_years (
  id             uuid primary key default gen_random_uuid(),
  label          text not null
                   constraint academic_years_label_key unique
                   constraint academic_years_label_not_blank
                   check (length(btrim(label)) > 0),
  starts_on      date not null,
  ends_on        date not null,
  sem1_starts_on date,
  sem1_ends_on   date,
  sem2_starts_on date,
  sem2_ends_on   date,
  created_at     timestamptz not null default now(),

  constraint academic_years_dates_in_order
    check (starts_on < ends_on),
  constraint academic_years_no_overlap
    exclude using gist (daterange(starts_on, ends_on, '[]') with &&),
  constraint academic_years_sem1_pair
    check ((sem1_starts_on is null) = (sem1_ends_on is null)),
  constraint academic_years_sem2_pair
    check ((sem2_starts_on is null) = (sem2_ends_on is null)),
  -- A comparison with null is not a violation, so empty semesters pass.
  constraint academic_years_sem1_inside
    check (starts_on <= sem1_starts_on and sem1_starts_on < sem1_ends_on and sem1_ends_on <= ends_on),
  constraint academic_years_sem2_inside
    check (starts_on <= sem2_starts_on and sem2_starts_on < sem2_ends_on and sem2_ends_on <= ends_on),
  constraint academic_years_sems_in_order
    check (sem1_ends_on < sem2_starts_on)
);

-- ---------------------------------------------------------------
-- People: students and staff
-- ---------------------------------------------------------------
create table if not exists public.people (
  id             uuid primary key default gen_random_uuid(),
  -- Must already be lowercase; importers lowercase it first.
  email          text not null
                   constraint people_email_key unique
                   constraint people_email_format
                   check (email = lower(email) and email ~ '^[^@[:space:]]+@[^@[:space:]]+$'),
  -- Null for staff.
  usn            text
                   constraint people_usn_key unique
                   constraint people_usn_format
                   check (usn ~ '^[A-Z0-9]+$'),
  full_name      text not null
                   constraint people_full_name_not_blank
                   check (length(btrim(full_name)) > 0),
  branch         text,
  cluster        text
                   constraint people_cluster_known
                   check (cluster in ('A', 'B', 'C', 'D', 'E')),
  section        text,
  admission_year smallint
                   constraint people_admission_year_range
                   check (admission_year between 2000 and 2100),
  entry_type     text
                   constraint people_entry_type_known
                   check (entry_type in ('regular', 'lateral')),
  active         boolean not null default true,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);

-- set_updated_at() comes from migration 001.
drop trigger if exists people_set_updated_at on public.people;
create trigger people_set_updated_at
  before update on public.people
  for each row execute function public.set_updated_at();

-- ---------------------------------------------------------------
-- Roles: one person may hold several
-- ---------------------------------------------------------------
create table if not exists public.user_roles (
  person_id  uuid not null references public.people(id) on delete restrict,
  role       text not null
               constraint user_roles_role_known
               check (role in ('student', 'proctor', 'admin')),
  created_at timestamptz not null default now(),
  primary key (person_id, role)
);

-- ---------------------------------------------------------------
-- Proctor assignments: ends_at is null while the assignment is open.
-- To reassign, close the old row and insert a new one.
-- Nothing here checks that proctor_id holds the proctor role: access rules
-- must require BOTH the role and an open assignment.
-- ---------------------------------------------------------------
create table if not exists public.proctor_assignments (
  id         uuid primary key default gen_random_uuid(),
  student_id uuid not null references public.people(id) on delete restrict,
  proctor_id uuid not null references public.people(id) on delete restrict,
  starts_at  timestamptz not null default now(),
  ends_at    timestamptz,
  created_at timestamptz not null default now(),

  constraint proctor_assignments_not_self
    check (student_id <> proctor_id),
  constraint proctor_assignments_dates_in_order
    check (ends_at > starts_at)
);

create unique index if not exists proctor_assignments_one_open_idx
  on public.proctor_assignments (student_id) where ends_at is null;

create index if not exists proctor_assignments_proctor_id_idx
  on public.proctor_assignments (proctor_id);

-- ---------------------------------------------------------------
-- Who is signed in? Only the first two functions may call auth.*
-- ---------------------------------------------------------------
create or replace function public.current_user_id()
returns uuid
language sql
stable
set search_path = ''
as $$
  select auth.uid();
$$;

create or replace function public.current_user_email()
returns text
language sql
stable
set search_path = ''
as $$
  select lower(nullif(btrim(auth.jwt() ->> 'email'), ''));
$$;

-- SECURITY DEFINER: callers cannot read public.people themselves.
-- It takes no argument and returns only the caller's own id.
create or replace function public.current_person_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select p.id
  from public.people p
  where p.email = public.current_user_email()
    and p.active;
$$;

-- Older projects grant EXECUTE to anon directly, so revoking from public
-- alone is not enough.
revoke all on function public.current_user_id() from public, anon;
revoke all on function public.current_user_email() from public, anon;
revoke all on function public.current_person_id() from public, anon;
grant execute on function public.current_user_id() to authenticated;
grant execute on function public.current_user_email() to authenticated;
grant execute on function public.current_person_id() to authenticated;

-- ---------------------------------------------------------------
-- Lock the tables
-- ---------------------------------------------------------------
alter table public.academic_years enable row level security;
alter table public.people enable row level security;
alter table public.user_roles enable row level security;
alter table public.proctor_assignments enable row level security;

revoke all on public.academic_years from anon, authenticated;
revoke all on public.people from anon, authenticated;
revoke all on public.user_roles from anon, authenticated;
revoke all on public.proctor_assignments from anon, authenticated;

commit;
