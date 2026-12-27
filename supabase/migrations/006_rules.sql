-- 006_rules.sql
-- V2-12: the points rules as versioned tables, seeded with version 1 from
-- frontend/src/rules/rulesData.js. Source of truth: docs/RULES.md.
--
-- A published rule set is frozen. To change a rule, add a new version as a
-- draft, publish it, then point rule_assignments at it.
--
-- Ids are permanent: publishing is refused if an id from an already
-- published version is missing. To remove an item, set retired = true.
-- Publishing is also refused if points do not fit under their caps.
--
-- Default deny: RLS is on and there are no policies or table grants yet.
-- Those arrive with the row level security migration (V2-07).
--
-- One transaction: if anything fails, nothing is kept. Safe to run more than
-- once, but the revokes below also remove grants added by LATER migrations:
-- if you re-run this file, re-run the later ones too.
--
-- PENDING-DEAN marks a default that is waiting for an answer from the Dean.

begin;

-- ---------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------
create table if not exists public.rule_sets (
  version        integer primary key
                   constraint rule_sets_version_positive check (version > 0),
  label          text not null
                   constraint rule_sets_label_not_blank check (length(btrim(label)) > 0),
  status         text not null default 'draft'
                   constraint rule_sets_status_known check (status in ('draft', 'published')),
  published_at   timestamptz,
  regular_target integer not null default 100
                   constraint rule_sets_regular_target_positive check (regular_target > 0),
  lateral_target integer not null default 75
                   constraint rule_sets_lateral_target_positive check (lateral_target > 0),
  yearly_minimum integer not null default 30
                   constraint rule_sets_yearly_minimum_not_negative check (yearly_minimum >= 0),
  created_at     timestamptz not null default now(),

  constraint rule_sets_published_at_matches
    check ((status = 'published') = (published_at is not null))
);

-- An extra cap shared by several categories.
create table if not exists public.rule_groups (
  rule_set_version integer not null references public.rule_sets(version) on delete restrict,
  id               text not null
                     constraint rule_groups_id_format check (id ~ '^[a-z0-9_]+$'),
  label            text not null
                     constraint rule_groups_label_not_blank check (length(btrim(label)) > 0),
  cap              integer not null
                     constraint rule_groups_cap_positive check (cap > 0),
  display_order    integer not null,

  primary key (rule_set_version, id),
  -- Deferrable, so one statement can swap two positions.
  constraint rule_groups_order_key unique (rule_set_version, display_order) deferrable
);

create table if not exists public.rule_categories (
  rule_set_version integer not null references public.rule_sets(version) on delete restrict,
  id               text not null
                     constraint rule_categories_id_format check (id ~ '^[a-z0-9_]+$'),
  label            text not null
                     constraint rule_categories_label_not_blank check (length(btrim(label)) > 0),
  cap              integer not null
                     constraint rule_categories_cap_positive check (cap > 0),
  -- Null means no group cap applies.
  group_id         text,
  retired          boolean not null default false,
  display_order    integer not null,

  primary key (rule_set_version, id),
  constraint rule_categories_group_fkey
    foreign key (rule_set_version, group_id)
    references public.rule_groups (rule_set_version, id) on delete restrict,
  constraint rule_categories_order_key unique (rule_set_version, display_order) deferrable
);

-- An activity id is unique only inside its category.
create table if not exists public.rule_activities (
  rule_set_version integer not null,
  category_id      text not null,
  id               text not null
                     constraint rule_activities_id_format check (id ~ '^[a-z0-9_]+$'),
  label            text not null
                     constraint rule_activities_label_not_blank check (length(btrim(label)) > 0),
  cap              integer not null
                     constraint rule_activities_cap_positive check (cap > 0),
  -- True: an entry may replace an earlier stage of the same work.
  stages           boolean not null default false,
  retired          boolean not null default false,
  display_order    integer not null,

  primary key (rule_set_version, category_id, id),
  constraint rule_activities_category_fkey
    foreign key (rule_set_version, category_id)
    references public.rule_categories (rule_set_version, id) on delete restrict,
  constraint rule_activities_order_key
    unique (rule_set_version, category_id, display_order) deferrable
);

-- A criteria id is unique only inside its activity.
create table if not exists public.rule_criteria (
  rule_set_version integer not null,
  category_id      text not null,
  activity_id      text not null,
  id               text not null
                     constraint rule_criteria_id_format check (id ~ '^[a-z0-9_]+$'),
  label            text not null
                     constraint rule_criteria_label_not_blank check (length(btrim(label)) > 0),
  point_type       text not null
                     constraint rule_criteria_point_type_known
                     check (point_type in ('fixed', 'perUnit', 'assessed')),
  -- fixed: the value. assessed: the ceiling. perUnit: null.
  -- The upper limits also refuse NaN, which sorts above every number.
  points           numeric
                     constraint rule_criteria_points_range
                     check (points > 0 and points <= 1000 and points = round(points, 1)),
  -- perUnit only.
  points_per_unit  numeric
                     constraint rule_criteria_points_per_unit_range
                     check (points_per_unit > 0 and points_per_unit <= 1000
                            and points_per_unit = round(points_per_unit, 4)),
  unit             text
                     constraint rule_criteria_unit_not_blank check (length(btrim(unit)) > 0),
  min_units        integer
                     constraint rule_criteria_min_units_positive check (min_units >= 1),
  -- Awarded points must be a multiple of this.
  step             numeric not null default 1
                     constraint rule_criteria_step_range
                     check (step > 0 and step <= 1000 and step = round(step, 1)),
  award_mode       text not null default 'up_to_max'
                     constraint rule_criteria_award_mode_known
                     check (award_mode in ('up_to_max', 'fixed')),
  report_required  boolean not null default false,
  photos_required  boolean not null default false,
  retired          boolean not null default false,
  display_order    integer not null,

  primary key (rule_set_version, category_id, activity_id, id),
  constraint rule_criteria_activity_fkey
    foreign key (rule_set_version, category_id, activity_id)
    references public.rule_activities (rule_set_version, category_id, id) on delete restrict,
  constraint rule_criteria_order_key
    unique (rule_set_version, category_id, activity_id, display_order) deferrable,

  -- "is null" is spelled out because a check that gives null passes.
  constraint rule_criteria_fields_fit_type check (
    case point_type
      when 'perUnit' then
        points is null
        and points_per_unit is not null and unit is not null and min_units is not null
      else
        points is not null
        and points_per_unit is null and unit is null and min_units is null
    end
  ),
  -- A judged activity has no figure that could be awarded as it is.
  constraint rule_criteria_assessed_not_fixed
    check (point_type <> 'assessed' or award_mode = 'up_to_max')
);

-- Which rule set applies to which admission year. An empty year is the default.
create table if not exists public.rule_assignments (
  id               uuid primary key default gen_random_uuid(),
  admission_year   smallint
                     constraint rule_assignments_year_key unique
                     constraint rule_assignments_year_range
                     check (admission_year between 2000 and 2100),
  rule_set_version integer not null references public.rule_sets(version) on delete restrict,
  created_at       timestamptz not null default now()
);

-- "unique" allows many nulls, so the single default needs its own index.
create unique index if not exists rule_assignments_one_default_idx
  on public.rule_assignments ((true)) where admission_year is null;

-- ---------------------------------------------------------------
-- Freezing
-- The trigger functions are SECURITY DEFINER: an access rule that hides a
-- rule set from the caller must not make it look unpublished.
-- ---------------------------------------------------------------
create or replace function public.guard_rule_set()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  missing text;
  too_high text;
begin
  if tg_op = 'INSERT' then
    if new.status = 'published' then
      raise exception 'Rule set % must be added as a draft and published later', new.version
        using errcode = 'check_violation', constraint = 'rule_set_starts_as_draft';
    end if;
    return new;
  end if;

  if old.status = 'published' then
    raise exception 'Rule set % is published and cannot be changed. Add a new version', old.version
      using errcode = 'check_violation', constraint = 'rule_set_frozen';
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;

  if new.status = 'published' then
    -- One publish at a time, so two drafts cannot miss each other's ids.
    perform pg_advisory_xact_lock(hashtext('public.rule_sets publish'));

    select string_agg(distinct gone.key, ', ' order by gone.key) into missing
    from (
      select c.id as key
      from public.rule_categories c
      join public.rule_sets s on s.version = c.rule_set_version and s.status = 'published'
      where not exists (
        select 1 from public.rule_categories n
        where n.rule_set_version = new.version and n.id = c.id)
      union all
      select concat_ws('/', a.category_id, a.id)
      from public.rule_activities a
      join public.rule_sets s on s.version = a.rule_set_version and s.status = 'published'
      where not exists (
        select 1 from public.rule_activities n
        where n.rule_set_version = new.version
          and (n.category_id, n.id) = (a.category_id, a.id))
      union all
      select concat_ws('/', k.category_id, k.activity_id, k.id)
      from public.rule_criteria k
      join public.rule_sets s on s.version = k.rule_set_version and s.status = 'published'
      where not exists (
        select 1 from public.rule_criteria n
        where n.rule_set_version = new.version
          and (n.category_id, n.activity_id, n.id) = (k.category_id, k.activity_id, k.id))
    ) gone;

    if missing is not null then
      raise exception 'Rule set % is missing published ids: %', new.version, missing
        using errcode = 'check_violation', constraint = 'rule_set_keeps_ids',
              hint = 'Keep the item and set retired = true.';
    end if;

    -- perUnit rows have no points of their own, so they are exempt.
    select string_agg(high.item, ', ' order by high.item) into too_high
    from (
      select format('%s/%s/%s (%s, activity cap %s)', k.category_id, k.activity_id, k.id, k.points, a.cap) as item
      from public.rule_criteria k
      join public.rule_activities a
        on (a.rule_set_version, a.category_id, a.id) = (k.rule_set_version, k.category_id, k.activity_id)
      where k.rule_set_version = new.version
        and k.point_type in ('fixed', 'assessed')
        and k.points > a.cap
      union all
      select format('%s/%s (cap %s, category cap %s)', a.category_id, a.id, a.cap, c.cap)
      from public.rule_activities a
      join public.rule_categories c
        on (c.rule_set_version, c.id) = (a.rule_set_version, a.category_id)
      where a.rule_set_version = new.version
        and a.cap > c.cap
    ) high;

    if too_high is not null then
      raise exception 'Rule set % has values above their cap: %', new.version, too_high
        using errcode = 'check_violation', constraint = 'rule_set_fits_caps';
    end if;
  end if;

  return new;
end $$;

-- For groups, categories, activities and criteria. Checks the old and the new
-- version, so a row cannot be moved into or out of a published set.
create or replace function public.guard_rule_row()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  versions integer[];
begin
  if tg_op = 'INSERT' then
    versions := array[new.rule_set_version];
  elsif tg_op = 'DELETE' then
    versions := array[old.rule_set_version];
  else
    versions := array[old.rule_set_version, new.rule_set_version];
  end if;

  -- The lock makes a publish and an edit of the same draft wait for each other.
  perform 1 from public.rule_sets s
    where s.version = any (versions) order by s.version for share;

  if exists (
    select 1 from public.rule_sets s
    where s.version = any (versions) and s.status = 'published'
  ) then
    raise exception 'This rule set is published: % on % is refused. Add a new version',
      tg_op, tg_table_name
      using errcode = 'check_violation', constraint = 'rule_set_frozen';
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end $$;

-- TRUNCATE does not fire row triggers.
create or replace function public.refuse_rule_truncate()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'TRUNCATE on % is refused: it would empty published rule sets', tg_table_name
    using errcode = 'check_violation', constraint = 'rule_set_frozen';
end $$;

-- An unknown version is left to the foreign key.
create or replace function public.guard_rule_assignment()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from public.rule_sets s
    where s.version = new.rule_set_version and s.status <> 'published'
  ) then
    raise exception 'Rule set % is not published and cannot be assigned', new.rule_set_version
      using errcode = 'check_violation', constraint = 'rule_assignments_published_only';
  end if;
  return new;
end $$;

drop trigger if exists rule_sets_guard on public.rule_sets;
create trigger rule_sets_guard
  before insert or update or delete on public.rule_sets
  for each row execute function public.guard_rule_set();

drop trigger if exists rule_groups_guard on public.rule_groups;
create trigger rule_groups_guard
  before insert or update or delete on public.rule_groups
  for each row execute function public.guard_rule_row();

drop trigger if exists rule_categories_guard on public.rule_categories;
create trigger rule_categories_guard
  before insert or update or delete on public.rule_categories
  for each row execute function public.guard_rule_row();

drop trigger if exists rule_activities_guard on public.rule_activities;
create trigger rule_activities_guard
  before insert or update or delete on public.rule_activities
  for each row execute function public.guard_rule_row();

drop trigger if exists rule_criteria_guard on public.rule_criteria;
create trigger rule_criteria_guard
  before insert or update or delete on public.rule_criteria
  for each row execute function public.guard_rule_row();

drop trigger if exists rule_sets_no_truncate on public.rule_sets;
create trigger rule_sets_no_truncate
  before truncate on public.rule_sets
  for each statement execute function public.refuse_rule_truncate();

drop trigger if exists rule_groups_no_truncate on public.rule_groups;
create trigger rule_groups_no_truncate
  before truncate on public.rule_groups
  for each statement execute function public.refuse_rule_truncate();

drop trigger if exists rule_categories_no_truncate on public.rule_categories;
create trigger rule_categories_no_truncate
  before truncate on public.rule_categories
  for each statement execute function public.refuse_rule_truncate();

drop trigger if exists rule_activities_no_truncate on public.rule_activities;
create trigger rule_activities_no_truncate
  before truncate on public.rule_activities
  for each statement execute function public.refuse_rule_truncate();

drop trigger if exists rule_criteria_no_truncate on public.rule_criteria;
create trigger rule_criteria_no_truncate
  before truncate on public.rule_criteria
  for each statement execute function public.refuse_rule_truncate();

drop trigger if exists rule_assignments_guard on public.rule_assignments;
create trigger rule_assignments_guard
  before insert or update on public.rule_assignments
  for each row execute function public.guard_rule_assignment();

-- ---------------------------------------------------------------
-- Lookup: the year's rule set, else the default, else null.
-- SECURITY DEFINER: callers cannot read the tables themselves.
-- ---------------------------------------------------------------
create or replace function public.rule_set_for_admission_year(year integer)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select a.rule_set_version
  from public.rule_assignments a
  where a.admission_year = year or a.admission_year is null
  order by a.admission_year nulls last
  limit 1;
$$;

-- Older projects grant EXECUTE to these roles directly, so revoking from
-- public alone is not enough.
revoke all on function public.rule_set_for_admission_year(integer)
  from public, anon, authenticated, service_role;
grant execute on function public.rule_set_for_admission_year(integer) to authenticated;

revoke all on function public.guard_rule_set() from public, anon, authenticated, service_role;
revoke all on function public.guard_rule_row() from public, anon, authenticated, service_role;
revoke all on function public.refuse_rule_truncate() from public, anon, authenticated, service_role;
revoke all on function public.guard_rule_assignment() from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------
-- Lock the tables
-- ---------------------------------------------------------------
alter table public.rule_sets enable row level security;
alter table public.rule_groups enable row level security;
alter table public.rule_categories enable row level security;
alter table public.rule_activities enable row level security;
alter table public.rule_criteria enable row level security;
alter table public.rule_assignments enable row level security;

revoke all on public.rule_sets from anon, authenticated;
revoke all on public.rule_groups from anon, authenticated;
revoke all on public.rule_categories from anon, authenticated;
revoke all on public.rule_activities from anon, authenticated;
revoke all on public.rule_criteria from anon, authenticated;
revoke all on public.rule_assignments from anon, authenticated;

-- ---------------------------------------------------------------
-- Version 1, same ids and values as rulesData.js (checked by run.sh).
-- Skipped when it exists, so a re-run never touches the published set or a
-- default that was changed later.
-- ---------------------------------------------------------------
do $$
begin
  if exists (select 1 from public.rule_sets where version = 1) then
    return;
  end if;

  insert into public.rule_sets (version, label, regular_target, lateral_target, yearly_minimum)
  values (1, 'BMSCE activity points, version 1', 100, 75, 30);

  -- PENDING-DEAN: which categories belong to these groups. None is assigned
  -- yet, so these caps are not applied.
  insert into public.rule_groups (rule_set_version, id, label, cap, display_order) values
    (1, 'college', 'College', 60, 1),
    (1, 'ngo', 'NGO', 40, 2);

  -- PENDING-DEAN: group_id is null everywhere until the Dean answers.
  insert into public.rule_categories (rule_set_version, id, label, cap, group_id, display_order) values
    (1, 'nss_clubs', 'NSS & club activities', 20, null, 1),
    (1, 'professional_bodies', 'Professional body activities (IEEE/ACM etc.)', 20, null, 2),
    (1, 'fest_phaseshift', 'PHASESHIFT', 20, null, 3),
    (1, 'fest_utsav', 'UTSAV', 20, null, 4),
    (1, 'publications', 'Publications', 20, null, 5),
    (1, 'patents', 'Patents', 20, null, 6),
    (1, 'qualifying_exams', 'Qualifying exams', 20, null, 7),
    (1, 'health', 'Health-related activities', 20, null, 8),
    (1, 'value_added_courses', 'Value-added courses', 20, null, 9),
    -- PENDING-DEAN: may be the same category as value-added courses.
    (1, 'seminars_workshops', 'Seminars / workshops, participation', 20, null, 10),
    (1, 'teaching_govt_school', 'Teaching government school students', 20, null, 11),
    (1, 'teaching_online_ngo', 'Teaching online with Free Vidya / NGOs', 20, null, 12),
    (1, 'national_events', 'National events by NGOs (e.g. All India Essay Writing)', 20, null, 13),
    (1, 'project_beyond_curriculum', 'Project beyond the curriculum, solving a societal problem', 20, null, 14),
    (1, 'club_coordinator', 'Club coordinator (organised at least 10 events)', 20, null, 15),
    (1, 'class_representative', 'Class Representative', 20, null, 16),
    (1, 'dept_seminar_organizing', 'Organising a department seminar/webinar', 5, null, 17),
    (1, 'sponsorship', 'Securing sponsorship for events', 20, null, 18);

  insert into public.rule_activities (rule_set_version, category_id, id, label, cap, stages, display_order) values
    (1, 'nss_clubs', 'blood_donation', 'Blood donation', 20, false, 1),
    (1, 'nss_clubs', 'book_drive', 'Book collection drive', 20, false, 2),
    (1, 'nss_clubs', 'indec', 'INDEC (Industrial Engineering Club) activity', 20, false, 3),
    (1, 'nss_clubs', 'other_club_activity', 'Other NSS / NCC / club activity', 20, false, 4),
    (1, 'professional_bodies', 'leadership', 'Leadership / organising role', 20, false, 1),
    (1, 'fest_phaseshift', 'phaseshift_role', 'PHASESHIFT role', 20, false, 1),
    (1, 'fest_utsav', 'utsav_role', 'UTSAV role', 20, false, 1),
    (1, 'publications', 'publication', 'Publication', 20, true, 1),
    (1, 'patents', 'patent', 'Patent', 20, true, 1),
    (1, 'qualifying_exams', 'exam', 'GATE / CAT / GRE / Govt. exam', 20, true, 1),
    (1, 'health', 'walkathon', 'Walkathon, 10,000 steps/day via the IMPACT app', 20, false, 1),
    (1, 'value_added_courses', 'course', 'Value-added course', 20, false, 1),
    (1, 'seminars_workshops', 'participation', 'Seminar / workshop participation', 20, false, 1),
    (1, 'teaching_govt_school', 'teaching', 'Teaching', 20, false, 1),
    (1, 'teaching_online_ngo', 'teaching', 'Online teaching', 20, false, 1),
    (1, 'national_events', 'national_event', 'National event', 20, false, 1),
    (1, 'project_beyond_curriculum', 'project', 'Project', 20, false, 1),
    (1, 'club_coordinator', 'coordinator', 'Club coordinator role', 20, false, 1),
    (1, 'class_representative', 'class_rep', 'Class Representative', 20, false, 1),
    (1, 'dept_seminar_organizing', 'organizer', 'Organiser', 5, false, 1),
    (1, 'sponsorship', 'sponsorship', 'Sponsorship obtained', 20, false, 1);

  -- These defaults are left to the table and apply to every row below:
  -- PENDING-DEAN: award_mode 'up_to_max' (are the figures fixed or a maximum?).
  -- PENDING-DEAN: report_required and photos_required false.
  -- PENDING-DEAN: step 1 for fixed and assessed (rulesData.js has no step there).

  insert into public.rule_criteria
    (rule_set_version, category_id, activity_id, id, label, point_type, points, step, display_order) values
    (1, 'nss_clubs', 'blood_donation', 'once_semester', 'Once in a semester', 'fixed', 10, 1, 1),
    (1, 'nss_clubs', 'blood_donation', 'more_than_once_year', 'More than once a year', 'fixed', 20, 1, 2),
    (1, 'nss_clubs', 'book_drive', 'coordinator', 'Coordinator', 'fixed', 5, 1, 1),
    (1, 'nss_clubs', 'book_drive', 'coordinator_4plus', 'Coordinator, 4 or more per year', 'fixed', 20, 1, 2),
    (1, 'nss_clubs', 'indec', 'once_year', 'Once in a year', 'fixed', 20, 1, 1),
    (1, 'nss_clubs', 'other_club_activity', 'certified', 'Points as certified by faculty', 'assessed', 20, 1, 1),
    (1, 'professional_bodies', 'leadership', 'chair_secretary_treasurer', 'Chairman / Secretary / Treasurer', 'fixed', 20, 1, 1),
    (1, 'professional_bodies', 'leadership', 'joint_sec_vice_chair', 'Joint Secretary / Vice Chairman', 'fixed', 20, 1, 2),
    (1, 'professional_bodies', 'leadership', 'ec_member', 'EC Member', 'fixed', 10, 1, 3),
    (1, 'fest_phaseshift', 'phaseshift_role', 'core', 'Core committee', 'fixed', 20, 1, 1),
    (1, 'fest_phaseshift', 'phaseshift_role', 'senior_coordinator', 'Senior coordinator', 'fixed', 18, 1, 2),
    (1, 'fest_phaseshift', 'phaseshift_role', 'junior_event_coordinator', 'Junior / Event coordinator', 'fixed', 14, 1, 3),
    (1, 'fest_phaseshift', 'phaseshift_role', 'volunteer', 'Volunteer / Event volunteer', 'fixed', 10, 1, 4),
    (1, 'fest_phaseshift', 'phaseshift_role', 'club_coordinator', 'Club coordinator', 'fixed', 18, 1, 5),
    (1, 'fest_utsav', 'utsav_role', 'core', 'Core committee', 'fixed', 20, 1, 1),
    (1, 'fest_utsav', 'utsav_role', 'senior_coordinator', 'Senior coordinator', 'fixed', 18, 1, 2),
    (1, 'fest_utsav', 'utsav_role', 'junior_event_coordinator', 'Junior / Event coordinator', 'fixed', 14, 1, 3),
    (1, 'fest_utsav', 'utsav_role', 'volunteer', 'Volunteer / Event volunteer', 'fixed', 10, 1, 4),
    (1, 'fest_utsav', 'utsav_role', 'club_coordinator', 'Club coordinator', 'fixed', 18, 1, 5),
    (1, 'publications', 'publication', 'wos_scopus_journal_submitted', 'WOS/Scopus journal, submitted', 'fixed', 10, 1, 1),
    (1, 'publications', 'publication', 'wos_scopus_journal_published', 'WOS/Scopus journal, published', 'fixed', 20, 1, 2),
    (1, 'publications', 'publication', 'scopus_conference_submitted', 'Scopus conference, submitted', 'fixed', 10, 1, 3),
    (1, 'publications', 'publication', 'scopus_conference_published', 'Scopus conference, published', 'fixed', 15, 1, 4),
    (1, 'publications', 'publication', 'other_published', 'Other journal/conference, published', 'fixed', 5, 1, 5),
    (1, 'publications', 'publication', 'project_to_paper', 'Project to paper', 'fixed', 20, 1, 6),
    (1, 'patents', 'patent', 'filed', 'Filing', 'fixed', 10, 1, 1),
    (1, 'patents', 'patent', 'granted', 'Granted', 'fixed', 20, 1, 2),
    (1, 'qualifying_exams', 'exam', 'appeared', 'Appeared', 'fixed', 5, 1, 1),
    (1, 'qualifying_exams', 'exam', 'qualified', 'Qualified', 'fixed', 10, 1, 2),
    (1, 'qualifying_exams', 'exam', 'good_national_rank', 'Good national ranking', 'fixed', 20, 1, 3),
    (1, 'qualifying_exams', 'exam', 'govt_exam_cleared', 'Cleared Govt. exam', 'fixed', 20, 1, 4),
    (1, 'value_added_courses', 'course', 'one_week', 'One-week course', 'fixed', 10, 1, 1),
    (1, 'value_added_courses', 'course', 'two_weeks_plus', 'Two weeks or more', 'fixed', 20, 1, 2),
    (1, 'seminars_workshops', 'participation', 'certified', 'Points as certified', 'assessed', 20, 1, 1),
    (1, 'teaching_govt_school', 'teaching', 'certified', 'Points as certified by faculty', 'assessed', 20, 1, 1),
    (1, 'teaching_online_ngo', 'teaching', 'certified', 'Points as certified by faculty', 'assessed', 20, 1, 1),
    (1, 'national_events', 'national_event', 'participation', 'Participation', 'fixed', 10, 1, 1),
    (1, 'national_events', 'national_event', 'winner', 'Winner', 'fixed', 20, 1, 2),
    (1, 'project_beyond_curriculum', 'project', 'project', 'Project completed', 'fixed', 10, 1, 1),
    -- PENDING-DEAN: "20 for a winner" is unclear and not included.
    (1, 'project_beyond_curriculum', 'project', 'national_competition', 'Entered in a national-level competition', 'fixed', 20, 1, 2),
    (1, 'club_coordinator', 'coordinator', 'main_coordinator', 'Main coordinator', 'fixed', 20, 1, 1),
    (1, 'club_coordinator', 'coordinator', 'coordinator', 'Coordinator', 'fixed', 10, 1, 2),
    (1, 'dept_seminar_organizing', 'organizer', 'certified', 'Points as certified', 'assessed', 5, 1, 1);

  insert into public.rule_criteria
    (rule_set_version, category_id, activity_id, id, label, point_type,
     points_per_unit, unit, min_units, step, display_order) values
    (1, 'health', 'walkathon', 'per_day', 'Per day walked', 'perUnit', 2, 'days', 1, 1, 1),
    (1, 'class_representative', 'class_rep', 'per_year', 'Per year served', 'perUnit', 5, 'years', 1, 1, 1),
    -- 1 point per ₹10,000. PENDING-DEAN: the rounding step (0.1, 0.5 or whole ₹25,000 blocks).
    (1, 'sponsorship', 'sponsorship', 'per_rupee', 'Per ₹ obtained', 'perUnit', 0.0001, '₹', 1, 0.1, 1);

  update public.rule_sets set status = 'published', published_at = now() where version = 1;

  insert into public.rule_assignments (admission_year, rule_set_version) values (null, 1);
end $$;

commit;
