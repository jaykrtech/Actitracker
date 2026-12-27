// The version 2 points calculation, for instant previews in the app.
// Source of truth: docs/RULES.md, section 3 and "Version 2 differences".
//
// The database has the same calculation in supabase/migrations/008_points.sql
// and decides the official result. Change both together: supabase/tests/run.sh
// compares them. Results use the same field names as the SQL functions.
//
// Pure: no Supabase, no React, no current time. Arithmetic is in whole tenths
// of a point.
import { findCriteria, scalePointsPerUnit, toTenths } from '../rules/engine.js';

export const MAX_AWARD = 1000; // the limit of submissions.awarded_points
const PPU_PER_TENTH = 1000; // scalePointsPerUnit() counts in 1/10000 of a point

const fromTenths = (tenths) => tenths / 10;
const sum = (numbers) => numbers.reduce((total, n) => total + n, 0);
const byOrder = (a, b) => a.display_order - b.display_order;

export const activityKey = (categoryId, activityId) => `${categoryId}/${activityId}`;

/**
 * Turn the rows of ONE rule version, as they are in the database, into the
 * shape the other functions take. Call it once and reuse the result.
 * rows: { set, groups, categories, activities, criteria }
 */
export function prepareRules(rows) {
  const { version } = rows.set;
  const own = (table) => {
    for (const row of rows[table]) {
      if (row.rule_set_version !== version) {
        throw new Error(`${table}: a row belongs to rule version ${row.rule_set_version}, not ${version}`);
      }
    }
    return [...rows[table]].sort(byOrder);
  };

  const categories = own('categories').map((c) => ({ ...c, activities: [] }));
  const categoryById = new Map(categories.map((c) => [c.id, c]));
  const activityByKey = new Map();
  for (const row of own('activities')) {
    const activity = { ...row, criteria: [] };
    categoryById.get(row.category_id).activities.push(activity);
    activityByKey.set(activityKey(row.category_id, row.id), activity);
  }
  for (const row of own('criteria')) {
    activityByKey.get(activityKey(row.category_id, row.activity_id)).criteria.push(row);
  }
  const groups = own('groups');
  return { set: rows.set, groups, groupById: new Map(groups.map((g) => [g.id, g])), categories };
}

// ---- a. Ceiling ----

/** Ceiling in tenths for one criteria row. Units matter only for perUnit. */
export function criteriaCeilingTenths(criteria, units) {
  if (criteria.point_type !== 'perUnit') return toTenths(criteria.points);
  const whole = Number(units);
  if (!Number.isSafeInteger(whole) || whole < criteria.min_units) return 0;
  // The limit comes before the rounding, so the result is a multiple of the step.
  const worth = Math.min(whole * scalePointsPerUnit(criteria.points_per_unit), MAX_AWARD * 10 * PPU_PER_TENTH);
  const step = toTenths(criteria.step);
  return Math.floor(worth / (step * PPU_PER_TENTH)) * step;
}

const find = (submission, rules) =>
  findCriteria(rules, submission.category_id, submission.activity_id, submission.criteria_id);

/**
 * The most points this submission can be awarded. Caps play no part.
 * null: its ids are not in these rules. 0: the units are missing, not whole or
 * below the minimum.
 */
export function submissionCeiling(submission, rules) {
  const { criteria } = find(submission, rules);
  return criteria ? fromTenths(criteriaCeilingTenths(criteria, submission.units)) : null;
}

// ---- order ----

const TIMESTAMP =
  /^(\d{4,6})-(\d\d)-(\d\d)[T ](\d\d):(\d\d)(?::(\d\d)(?:\.(\d{1,6}))?)?(?:Z|([+-])(\d\d)(?::?(\d\d))?)$/;

/**
 * [seconds, microseconds] of a timestamp as the database writes it. A Date
 * would lose the microseconds, and with them the order of close events.
 * Anything unreadable sorts last.
 */
export function timestampKey(value) {
  const m = TIMESTAMP.exec(value ?? '');
  if (!m) return [Infinity, 0];
  const [, year, month, day, hour, minute, second = '00', fraction = '', sign, offsetHours, offsetMinutes = '0'] = m;
  const local = Date.parse(`+${year.padStart(6, '0')}-${month}-${day}T${hour}:${minute}:${second}Z`);
  if (Number.isNaN(local)) return [Infinity, 0];
  const offset = sign ? Number(`${sign}1`) * (Number(offsetHours) * 3600 + Number(offsetMinutes) * 60) : 0;
  return [local / 1000 - offset, Number(fraction.padEnd(6, '0'))];
}

const compare = (a, b) => (a < b ? -1 : Number(a > b));

// Lowercase, because the database compares uuids by value.
const idKey = (id) => String(id).toLowerCase();

const orderKey = (s) => [...timestampKey(s.event_starts_at), ...timestampKey(s.created_at), idKey(s.id)];

function compareKeys(a, b) {
  for (let i = 0; i < a.length; i += 1) {
    const difference = compare(a[i], b[i]);
    if (difference !== 0) return difference;
  }
  return 0;
}

// ---- stages ----

// Gives every submission in an activity with stages the id of its stage group.
// Links are followed through all of them, whatever their status.
function stageGroups(submissions, rules) {
  const staged = new Map();
  for (const s of submissions) {
    const { activity } = findCriteria(rules, s.category_id, s.activity_id, null);
    if (activity?.stages) staged.set(idKey(s.id), s);
  }
  const parent = new Map([...staged.keys()].map((id) => [id, id]));
  const root = (id) => {
    let at = id;
    while (parent.get(at) !== at) at = parent.get(at);
    parent.set(id, at);
    return at;
  };
  for (const [id, s] of staged) {
    const earlier = s.supersedes_id && staged.get(idKey(s.supersedes_id));
    if (earlier && earlier.category_id === s.category_id && earlier.activity_id === s.activity_id) {
      parent.set(root(id), root(idKey(earlier.id)));
    }
  }
  return (id) => (parent.has(id) ? root(id) : id);
}

// ---- b. Results ----

// Like points_results() in SQL, but in tenths and with the category and activity.
function evaluate(submissions, rules) {
  const groupOf = stageGroups(submissions, rules);
  const items = submissions
    .filter((s) => s.status === 'approved')
    .map((s) => ({ s, key: orderKey(s), raw: toTenths(s.awarded_points), ...find(s, rules) }))
    .sort((a, b) => compareKeys(a.key, b.key));

  // The highest stage counts. Items are in order, so on a tie the later one wins.
  const heads = new Map();
  for (const item of items) {
    if (item.error) continue;
    const group = groupOf(idKey(item.s.id));
    if (!heads.has(group) || item.raw >= heads.get(group).raw) heads.set(group, item);
  }

  const used = new Map();
  return items.map((item) => {
    const { s, raw, category, activity, error } = item;
    const result = { id: s.id, category, activity, raw, counted: 0, excess: 0, status: 'counted', reasons: [] };
    if (error) return { ...result, status: 'invalid', reasons: [error] };

    const head = heads.get(groupOf(idKey(s.id)));
    if (head !== item) {
      return { ...result, status: 'superseded', reasons: [`Replaced by a higher stage: "${head.s.event_name}"`] };
    }

    const caps = [
      { key: `activity ${activityKey(category.id, activity.id)}`, kind: 'Activity', ...activity },
      { key: `category ${category.id}`, kind: 'Category', ...category },
    ];
    const group = rules.groupById.get(category.group_id);
    if (group) caps.push({ key: `group ${group.id}`, kind: 'Group', ...group });
    const usedOf = (cap) => used.get(cap.key) ?? 0;
    const left = (cap) => toTenths(cap.cap) - usedOf(cap);

    const room = Math.min(...caps.map(left));
    result.counted = Math.min(raw, room);
    result.excess = raw - result.counted;
    if (result.excess > 0) {
      result.status = result.counted > 0 ? 'partial' : 'excess';
      result.reasons = caps
        .filter((cap) => left(cap) === room)
        .map((cap) => `${cap.kind} "${cap.label}" maximum is ${cap.cap}; ${fromTenths(usedOf(cap))} already counted before this entry.`);
    }
    for (const cap of caps) used.set(cap.key, usedOf(cap) + result.counted);
    return result;
  });
}

const totalOf = (results, field) => sum(results.map((r) => r[field]));

/**
 * One result per APPROVED submission, in the order in which they use up the
 * caps, and the totals. `submissions` are all rows of one student.
 */
export function evaluateSubmissions(submissions, rules, { entryType } = {}) {
  const results = evaluate(submissions, rules);
  const counted = totalOf(results, 'counted');
  const target = entryType === 'lateral' ? rules.set.lateral_target : rules.set.regular_target;
  const countedWhere = (test) => fromTenths(totalOf(results.filter(test), 'counted'));

  return {
    results: results.map(({ id, raw, counted: own, excess, status, reasons }) => ({
      submission_id: id,
      raw: fromTenths(raw),
      counted: fromTenths(own),
      excess: fromTenths(excess),
      status,
      reasons,
    })),
    totals: {
      counted: fromTenths(counted),
      excess: fromTenths(totalOf(results, 'excess')),
      target,
      remaining: fromTenths(Math.max(0, toTenths(target) - counted)),
      by_category: Object.fromEntries(rules.categories.map((c) => [c.id, countedWhere((r) => r.category === c)])),
      by_activity: Object.fromEntries(rules.categories.flatMap((c) =>
        c.activities.map((a) => [activityKey(c.id, a.id), countedWhere((r) => r.activity === a)]))),
      by_group: Object.fromEntries(rules.groups.map((g) => [g.id, countedWhere((r) => r.category?.group_id === g.id)])),
    },
  };
}

// ---- d. If approved ----

const approvedAt = (submission, points) => ({ ...submission, status: 'approved', awarded_points: points });

function expectedPoints(submission, rules) {
  const ceiling = submissionCeiling(submission, rules) ?? 0;
  const claimed = Number(submission.claimed_points);
  return claimed > 0 && claimed <= ceiling ? claimed : ceiling;
}

/** The total if every pending submission were approved. */
export function totalIfApproved(submissions, rules) {
  const list = submissions.map((s) => (s.status === 'pending' ? approvedAt(s, expectedPoints(s, rules)) : s));
  return fromTenths(totalOf(evaluate(list, rules), 'counted'));
}

// ---- e. Gain ----

/**
 * What approving one submission at its ceiling would add to the total.
 * capped: the gain is 0 because of a cap, and not because another stage of the
 * same work is worth at least as much.
 */
export function submissionGain(submissionId, submissions, rules) {
  const one = submissions.find((s) => idKey(s.id) === idKey(submissionId));
  if (!one) throw new Error(`Submission ${submissionId} is not in the list`);
  if (one.status === 'approved') throw new Error(`Submission ${submissionId} is already approved`);

  const ceiling = submissionCeiling(one, rules);
  const before = evaluate(submissions, rules);
  const after = evaluate(submissions.map((s) => (s === one ? approvedAt(s, ceiling ?? 0) : s)), rules);
  const gain = totalOf(after, 'counted') - totalOf(before, 'counted');
  return {
    ceiling,
    gain: fromTenths(gain),
    // A replaced stage adds nothing to the excess, so more excess means a cap.
    capped: gain === 0 && totalOf(after, 'excess') > totalOf(before, 'excess'),
  };
}
