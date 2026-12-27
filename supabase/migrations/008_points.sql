-- 008_points.sql
-- V2-13: the points calculation. Source of truth: docs/RULES.md, section 3
-- and "Version 2 differences".
--
-- The app has the same calculation in frontend/src/points/points.js for
-- previews. Change both together: run.sh compares them.
--
-- The core functions (points_*) take a rule version and a list of submissions
-- of ONE student. The functions named after a student or a submission load the
-- rows and call the core.
--
-- Nobody using the app may execute any of these yet. They are SECURITY
-- INVOKER on purpose: an accidental grant would not open the tables.
--
-- One transaction: if anything fails, nothing is kept. Safe to run more than
-- once, but the revokes below also remove grants added by LATER migrations:
-- if you re-run this file, re-run the later ones too.

begin;

-- ---------------------------------------------------------------
-- Core
-- ---------------------------------------------------------------

-- The most points one submission can be awarded. Caps play no part.
-- Null: these ids are not in this rule version. 0: the units are missing, not
-- whole or below the minimum.
create or replace function public.points_ceiling(
  rule_version integer, category text, activity text, criteria text, units numeric)
returns numeric
language sql
stable
set search_path = ''
as $$
  select case
    when k.point_type <> 'perUnit' then k.points
    when points_ceiling.units >= k.min_units and points_ceiling.units = trunc(points_ceiling.units) then
      -- 1000 is the limit of submissions.awarded_points. It comes before the
      -- rounding, so the result is always a multiple of the step.
      -- div() is exact; "/" may round.
      div(least(points_ceiling.units * k.points_per_unit, 1000), k.step) * k.step
    else 0
  end
  from public.rule_criteria k
  where k.rule_set_version = rule_version
    and (k.category_id, k.activity_id, k.id) = (category, activity, criteria);
$$;

-- One row per APPROVED submission, in the order in which they use up the caps:
-- event_starts_at, created_at, id. An empty time sorts last.
create or replace function public.points_results(rule_version integer, list public.submissions[])
returns table (
  submission_id uuid,
  raw           numeric,
  counted       numeric,
  excess        numeric,
  status        text,
  reasons       text[]
)
language plpgsql
stable
set search_path = ''
as $$
declare
  -- Submissions in activities with stages, whatever their status.
  ids     uuid[];
  earlier integer[];  -- position in ids of the stage it replaces
  work    integer[];  -- submissions with the same number are the same work
  start_at integer;
  at_pos  integer;
  found_work integer;

  item    record;
  used    jsonb := '{}';
  activity_key text;
  category_key text;
  group_key    text;
  activity_used numeric;
  category_used numeric;
  group_used    numeric;
  room    numeric;
begin
  if not exists (select 1 from public.rule_sets s where s.version = rule_version) then
    raise exception 'Rule set % does not exist', coalesce(rule_version::text, '(none)')
      using errcode = 'no_data_found';
  end if;

  -- 1. Stage groups. A link counts only inside one activity that has stages.
  with staged as (
    select s.id, s.supersedes_id, s.category_id, s.activity_id,
           (row_number() over (order by s.id))::integer as pos
    from unnest(list) s
    join public.rule_activities a
      on a.rule_set_version = rule_version
     and (a.category_id, a.id) = (s.category_id, s.activity_id)
     and a.stages
  )
  select coalesce(array_agg(s.id order by s.pos), '{}'),
         coalesce(array_agg(e.pos order by s.pos), '{}')
    into ids, earlier
  from staged s
  left join staged e
    on e.id = s.supersedes_id
   and (e.category_id, e.activity_id) = (s.category_id, s.activity_id);

  work := array_fill(null::integer, array[cardinality(ids)]);

  -- Every submission has at most one link, so walking along the links from it
  -- ends at a first stage, in a loop, or at work that already has a number.
  for start_at in 1 .. cardinality(ids) loop
    at_pos := start_at;
    while at_pos is not null and work[at_pos] is null loop
      work[at_pos] := start_at;
      at_pos := earlier[at_pos];
    end loop;
    if at_pos is not null and work[at_pos] <> start_at then
      found_work := work[at_pos];
      at_pos := start_at;
      while work[at_pos] <> found_work loop
        work[at_pos] := found_work;
        at_pos := earlier[at_pos];
      end loop;
    end if;
  end loop;

  -- 2. Go through the approved submissions in order.
  for item in
    with approved as (
      select s.id, s.event_name, s.event_starts_at, s.created_at,
             s.awarded_points as points,
             s.category_id, s.activity_id, c.group_id,
             a.label as activity_label, a.cap as activity_cap,
             c.label as category_label, c.cap as category_cap,
             g.label as group_label, g.cap as group_cap,
             coalesce(w.number::text, s.id::text) as same_work,
             case
               when c.id is null then format('Unknown category "%s"', s.category_id)
               when a.id is null then format('Unknown activity "%s" in category "%s"', s.activity_id, s.category_id)
               when k.id is null then format('Unknown criteria "%s" in activity "%s"', s.criteria_id, s.activity_id)
             end as problem
      from unnest(list) s
      left join unnest(ids, work) as w(id, number) on w.id = s.id
      left join public.rule_categories c
        on c.rule_set_version = rule_version and c.id = s.category_id
      left join public.rule_groups g
        on g.rule_set_version = rule_version and g.id = c.group_id
      left join public.rule_activities a
        on a.rule_set_version = rule_version and (a.category_id, a.id) = (s.category_id, s.activity_id)
      left join public.rule_criteria k
        on k.rule_set_version = rule_version
       and (k.category_id, k.activity_id, k.id) = (s.category_id, s.activity_id, s.criteria_id)
      where s.status = 'approved'
    )
    select p.*,
           first_value(p.id) over highest as head_id,
           first_value(p.event_name) over highest as head_name
    from approved p
    window highest as (
      partition by p.problem is null, p.same_work
      order by p.points desc, p.event_starts_at desc nulls first, p.created_at desc nulls first, p.id desc)
    order by p.event_starts_at nulls last, p.created_at nulls last, p.id
  loop
    submission_id := item.id;
    raw := item.points;
    counted := 0;
    excess := 0;
    reasons := '{}';

    if item.problem is not null then
      status := 'invalid';
      reasons := array[item.problem];
      return next;
      continue;
    end if;

    if item.head_id <> item.id then
      status := 'superseded';
      reasons := array[format('Replaced by a higher stage: "%s"', item.head_name)];
      return next;
      continue;
    end if;

    activity_key := 'activity ' || item.category_id || '/' || item.activity_id;
    category_key := 'category ' || item.category_id;
    group_key := 'group ' || item.group_id;
    activity_used := coalesce((used ->> activity_key)::numeric, 0);
    category_used := coalesce((used ->> category_key)::numeric, 0);
    group_used := coalesce((used ->> group_key)::numeric, 0);

    -- least() skips the group when there is none.
    room := least(item.activity_cap - activity_used, item.category_cap - category_used, item.group_cap - group_used);
    counted := least(raw, room);
    excess := raw - counted;

    if excess = 0 then
      status := 'counted';
    else
      status := case when counted > 0 then 'partial' else 'excess' end;
      if item.activity_cap - activity_used = room then
        reasons := reasons || format('Activity "%s" maximum is %s; %s already counted before this entry.',
          item.activity_label, item.activity_cap, trim_scale(activity_used));
      end if;
      if item.category_cap - category_used = room then
        reasons := reasons || format('Category "%s" maximum is %s; %s already counted before this entry.',
          item.category_label, item.category_cap, trim_scale(category_used));
      end if;
      if item.group_cap - group_used = room then
        reasons := reasons || format('Group "%s" maximum is %s; %s already counted before this entry.',
          item.group_label, item.group_cap, trim_scale(group_used));
      end if;
    end if;

    used := used || jsonb_build_object(
      activity_key, activity_used + counted, category_key, category_used + counted);
    if group_key is not null then
      used := used || jsonb_build_object(group_key, group_used + counted);
    end if;
    return next;
  end loop;
end $$;

-- Totals as one JSON object. by_activity uses "category/activity" as its key.
-- An academic year is found by the event's start date in India.
create or replace function public.points_totals(
  rule_version integer, entry_type text, list public.submissions[])
returns jsonb
language sql
stable
set search_path = ''
as $$
  with result as materialized (
    select s.id, s.category_id, s.activity_id, s.event_starts_at, s.created_at,
           r.counted, r.excess, y.id as year_id
    from public.points_results(rule_version, list) r
    join unnest(list) s on s.id = r.submission_id
    left join public.academic_years y
      on (s.event_starts_at at time zone 'Asia/Kolkata')::date between y.starts_on and y.ends_on
  ),
  total as (
    select coalesce(sum(r.counted), 0) as counted, coalesce(sum(r.excess), 0) as excess from result r
  )
  select jsonb_build_object(
    'counted', t.counted,
    'excess', t.excess,
    'target', goal.points,
    'remaining', greatest(goal.points - t.counted, 0),
    'by_category', (
      select coalesce(jsonb_object_agg(c.id, (
        select coalesce(sum(r.counted), 0) from result r where r.category_id = c.id)), '{}')
      from public.rule_categories c where c.rule_set_version = rule_version),
    'by_activity', (
      select coalesce(jsonb_object_agg(a.category_id || '/' || a.id, (
        select coalesce(sum(r.counted), 0) from result r
        where (r.category_id, r.activity_id) = (a.category_id, a.id))), '{}')
      from public.rule_activities a where a.rule_set_version = rule_version),
    'by_group', (
      select coalesce(jsonb_object_agg(g.id, (
        select coalesce(sum(r.counted), 0)
        from result r
        join public.rule_categories c on c.rule_set_version = rule_version and c.id = r.category_id
        where c.group_id = g.id)), '{}')
      from public.rule_groups g where g.rule_set_version = rule_version),
    'by_year', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'academic_year_id', y.id, 'label', y.label,
        'counted', (select coalesce(sum(r.counted), 0) from result r where r.year_id = y.id)
      ) order by y.starts_on), '[]')
      from public.academic_years y),
    'outside_years', (
      select coalesce(jsonb_agg(jsonb_build_object('submission_id', r.id, 'counted', r.counted)
        order by r.event_starts_at, r.created_at, r.id), '[]')
      from result r where r.year_id is null)
  )
  from total t
  cross join lateral (
    select case when points_totals.entry_type = 'lateral' then s.lateral_target else s.regular_target end as points
    from public.rule_sets s where s.version = rule_version
  ) goal;
$$;

-- The same list with every pending submission approved: at its claim if that is
-- above 0 and not above the ceiling, otherwise at the ceiling.
create or replace function public.points_with_pending(rule_version integer, list public.submissions[])
returns public.submissions[]
language sql
stable
set search_path = ''
as $$
  select coalesce(array_agg(
    case when s.status = 'pending' then
      jsonb_populate_record(s, jsonb_build_object(
        'status', 'approved',
        'awarded_points',
          case when s.claimed_points > 0 and s.claimed_points <= c.ceiling then s.claimed_points
               else coalesce(c.ceiling, 0) end))
    else s end), '{}')
  from unnest(list) s
  cross join lateral (
    select public.points_ceiling(rule_version, s.category_id, s.activity_id, s.criteria_id, s.units) as ceiling
  ) c;
$$;

-- What approving one submission at its ceiling would add to the total.
-- capped: the gain is 0 because of a cap, and not because another stage of
-- the same work is worth at least as much.
create or replace function public.points_gain(
  rule_version integer, list public.submissions[], submission uuid,
  out ceiling numeric, out gain numeric, out capped boolean)
language plpgsql
stable
set search_path = ''
as $$
declare
  one public.submissions;
  before record;
  after record;
begin
  select (s).* into one from unnest(list) s where s.id = submission;
  if not found then
    raise exception 'Submission % is not in the list', submission using errcode = 'no_data_found';
  end if;
  if one.status = 'approved' then
    raise exception 'Submission % is already approved', submission using errcode = 'invalid_parameter_value';
  end if;

  ceiling := public.points_ceiling(rule_version, one.category_id, one.activity_id, one.criteria_id, one.units);

  select coalesce(sum(r.counted), 0) as counted, coalesce(sum(r.excess), 0) as excess into before
  from public.points_results(rule_version, list) r;

  select coalesce(sum(r.counted), 0) as counted, coalesce(sum(r.excess), 0) as excess into after
  from public.points_results(rule_version, (
    select array_agg(
      case when s.id = submission then
        jsonb_populate_record(s, jsonb_build_object('status', 'approved', 'awarded_points', coalesce(ceiling, 0)))
      else s end)
    from unnest(list) s)) r;

  gain := after.counted - before.counted;
  -- A replaced stage adds nothing to the excess, so more excess means a cap.
  capped := gain = 0 and after.excess > before.excess;
end $$;

-- ---------------------------------------------------------------
-- One student's rows
-- ---------------------------------------------------------------
create or replace function public.student_rule_version(student uuid)
returns integer
language plpgsql
stable
set search_path = ''
as $$
declare
  person record;
  found_version integer;
begin
  select p.admission_year into person from public.people p where p.id = student;
  if not found then
    raise exception 'Person % does not exist', student using errcode = 'no_data_found';
  end if;
  found_version := public.rule_set_for_admission_year(person.admission_year);
  if found_version is null then
    raise exception 'No rule set is assigned to admission year %', person.admission_year
      using errcode = 'no_data_found';
  end if;
  return found_version;
end $$;

create or replace function public.student_submissions(student uuid)
returns public.submissions[]
language sql
stable
set search_path = ''
as $$
  select coalesce(array_agg(s), '{}') from public.submissions s where s.student_id = student;
$$;

create or replace function public.student_points_results(student uuid)
returns table (
  submission_id uuid, raw numeric, counted numeric, excess numeric, status text, reasons text[])
language sql
stable
set search_path = ''
as $$
  select r.submission_id, r.raw, r.counted, r.excess, r.status, r.reasons
  from public.points_results(public.student_rule_version(student), public.student_submissions(student)) r;
$$;

-- points_totals() plus rule_version and if_approved, the total with every
-- pending submission approved.
create or replace function public.student_points_totals(student uuid)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  rule_version integer := public.student_rule_version(student);
  list public.submissions[] := public.student_submissions(student);
  kind text := (select p.entry_type from public.people p where p.id = student);
begin
  return public.points_totals(rule_version, kind, list) || jsonb_build_object(
    'rule_version', rule_version,
    'if_approved', (
      select coalesce(sum(r.counted), 0)
      from public.points_results(rule_version, public.points_with_pending(rule_version, list)) r));
end $$;

create or replace function public.submission_points_gain(
  submission uuid, out ceiling numeric, out gain numeric, out capped boolean)
language plpgsql
stable
set search_path = ''
as $$
declare
  student uuid := (select s.student_id from public.submissions s where s.id = submission);
begin
  if student is null then
    raise exception 'Submission % does not exist', submission using errcode = 'no_data_found';
  end if;
  select g.ceiling, g.gain, g.capped into ceiling, gain, capped
  from public.points_gain(public.student_rule_version(student), public.student_submissions(student), submission) g;
end $$;

-- ---------------------------------------------------------------
-- Lock the functions. Older projects grant EXECUTE to these roles directly,
-- so revoking from public alone is not enough.
-- ---------------------------------------------------------------
revoke all on function public.points_ceiling(integer, text, text, text, numeric)
  from public, anon, authenticated, service_role;
revoke all on function public.points_results(integer, public.submissions[])
  from public, anon, authenticated, service_role;
revoke all on function public.points_totals(integer, text, public.submissions[])
  from public, anon, authenticated, service_role;
revoke all on function public.points_with_pending(integer, public.submissions[])
  from public, anon, authenticated, service_role;
revoke all on function public.points_gain(integer, public.submissions[], uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.student_rule_version(uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.student_submissions(uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.student_points_results(uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.student_points_totals(uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.submission_points_gain(uuid)
  from public, anon, authenticated, service_role;

commit;
