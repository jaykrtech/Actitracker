// Test support only: rules and submissions as database rows. Used by the tests
// in this folder and by supabase/tests/compare_points.mjs. No Vitest imports,
// so plain Node can load it.
import v1 from '../rules/rulesData.js';
import { evaluateSubmissions, submissionCeiling, submissionGain, totalIfApproved } from './points.js';

const COLUMNS = {
  groups: { rule_set_version: null, id: null, label: null, cap: null, display_order: null },
  categories: {
    rule_set_version: null, id: null, label: null, cap: null, group_id: null, retired: false, display_order: null,
  },
  activities: {
    rule_set_version: null, category_id: null, id: null, label: null, cap: null, stages: false, retired: false,
    display_order: null,
  },
  criteria: {
    rule_set_version: null, category_id: null, activity_id: null, id: null, label: null, point_type: 'fixed',
    points: null, points_per_unit: null, unit: null, min_units: null, step: 1, award_mode: 'up_to_max',
    report_required: false, photos_required: false, retired: false, display_order: null,
  },
};

/**
 * Nested rules as table rows, with a display order from the position.
 * { version, regular_target, lateral_target, groups: [], categories: [{..., activities: [{..., criteria: []}]}] }
 */
export function rulesToRows({ version, regular_target = 100, lateral_target = 75, groups = [], categories }) {
  const rows = {
    set: { version, label: `Test ${version}`, regular_target, lateral_target, yearly_minimum: 30 },
    groups: [], categories: [], activities: [], criteria: [],
  };
  const add = (table, position, values) => {
    rows[table].push({ ...COLUMNS[table], rule_set_version: version, label: values.id, display_order: position + 1, ...values });
  };
  groups.forEach((g, i) => add('groups', i, g));
  categories.forEach(({ activities, ...c }, ci) => {
    add('categories', ci, c);
    activities.forEach(({ criteria, ...a }, ai) => {
      add('activities', ai, { ...a, category_id: c.id });
      criteria.forEach((k, ki) => add('criteria', ki, { ...k, category_id: c.id, activity_id: a.id }));
    });
  });
  return rows;
}

/** rulesData.js as rows. compare_rules.mjs proves that the database has the same values. */
export const v1Rows = () => rulesToRows({
  version: 1,
  regular_target: v1.targets.regular,
  lateral_target: v1.targets.lateral,
  groups: Object.entries(v1.groups).map(([id, g]) => ({ id, label: g.label, cap: g.cap })),
  categories: v1.categories.map((c) => ({
    id: c.id, label: c.label, cap: c.cap, group_id: c.group, retired: c.retired ?? false,
    activities: c.activities.map((a) => ({
      id: a.id, label: a.label, cap: a.cap, stages: a.stages, retired: a.retired ?? false,
      criteria: a.criteria.map((k) => ({
        id: k.id, label: k.label, point_type: k.type, points: k.points ?? k.max ?? null,
        points_per_unit: k.pointsPerUnit ?? null, unit: k.unit ?? null, min_units: k.minUnits ?? null,
        step: k.step ?? 1, retired: k.retired ?? false,
      })),
    })),
  })),
});

/** 7 -> 00000000-0000-0000-0000-000000000007 */
export const testId = (n) => `00000000-0000-0000-0000-${String(n).padStart(12, '0')}`;

/** A short submission from points_fixtures.json as a full database row. */
export function toSubmission({ id, rule, at, created = '2026-01-01T00:00:00+00:00', replaces, status = 'approved', awarded, ...rest }) {
  const [category_id, activity_id, criteria_id] = rule.split('/');
  return {
    id: testId(id),
    student_id: testId(999999),
    category_id,
    activity_id,
    criteria_id,
    supersedes_id: replaces === undefined ? null : testId(replaces),
    event_name: `Event ${id}`,
    event_starts_at: at.length === 10 ? `${at}T10:00:00+05:30` : at,
    event_ends_on: null,
    units: null,
    claimed_points: null,
    status,
    awarded_points: awarded ?? null,
    flags: {},
    version: 1,
    created_at: created,
    updated_at: created,
    ...rest,
  };
}

/** The rule sets of points_fixtures.json by name, as rows. "v1" is always there. */
export const fixtureRuleRows = (fixtures) => Object.fromEntries([
  ['v1', v1Rows()],
  ...Object.entries(fixtures.rule_sets).map(([name, nested]) => [name, rulesToRows(nested)]),
]);

/** Everything the calculation says about one student, in the shape compare_points.mjs reads from SQL. */
export function fullAnswer(submissions, rules, entryType) {
  return {
    ...evaluateSubmissions(submissions, rules, { entryType }),
    if_approved: totalIfApproved(submissions, rules),
    ceilings: Object.fromEntries(submissions.map((s) => [s.id, submissionCeiling(s, rules)])),
    gains: Object.fromEntries(submissions
      .filter((s) => s.status !== 'approved')
      .map((s) => [s.id, submissionGain(s.id, submissions, rules)])),
  };
}

/** A full answer in the short form that points_fixtures.json uses for its expected results. */
export function toExpected(answer, { ceiling }) {
  const short = (id) => String(Number(id.slice(-12)));
  const notZero = (totals) => Object.fromEntries(Object.entries(totals).filter(([, points]) => points !== 0));
  const { totals } = answer;
  return {
    results: answer.results.map((r) => [Number(short(r.submission_id)), r.status, r.raw, r.counted, r.excess]),
    reasons: Object.fromEntries(answer.results.filter((r) => r.reasons.length > 0).map((r) => [short(r.submission_id), r.reasons])),
    counted: totals.counted,
    excess: totals.excess,
    target: totals.target,
    remaining: totals.remaining,
    by_category: notZero(totals.by_category),
    by_group: notZero(totals.by_group),
    if_approved: answer.if_approved,
    gain: Object.fromEntries(Object.entries(answer.gains).map(([id, g]) => [short(id), [g.ceiling, g.gain, g.capped]])),
    ...(ceiling && { ceiling: Object.fromEntries(Object.keys(ceiling).map((n) => [n, answer.ceilings[testId(n)]])) }),
  };
}

export const pickFrom = (random, list) => list[Math.floor(random() * list.length)];
export const integerFrom = (random, low, high) => low + Math.floor(random() * (high - low + 1));

/** Small random rules with groups, stages, tight caps, decimals and retired criteria. */
export function randomRules(random, version, { categories = 4, maxCap = 20 } = {}) {
  const cap = (low = 3) => integerFrom(random, low, maxCap);
  const criteria = (id) => {
    const type = pickFrom(random, ['fixed', 'fixed', 'assessed', 'perUnit']);
    return {
      id,
      point_type: type,
      retired: random() < 0.1,
      ...(type === 'perUnit'
        ? {
          points_per_unit: pickFrom(random, [0.0001, 0.05, 0.25, 0.7, 2, 5]),
          unit: 'units',
          min_units: integerFrom(random, 1, 3),
          step: pickFrom(random, [0.1, 0.3, 0.5, 1]),
        }
        : { points: integerFrom(random, 1, 2 * maxCap) / 2 }),
    };
  };
  return rulesToRows({
    version,
    regular_target: integerFrom(random, 5, 100),
    lateral_target: integerFrom(random, 5, 75),
    groups: [{ id: 'g1', cap: cap(5) }, { id: 'g2', cap: cap(5) }],
    categories: Array.from({ length: integerFrom(random, 1, categories) }, (_, c) => ({
      id: `c${c}`,
      cap: cap(),
      group_id: pickFrom(random, [null, 'g1', 'g1', 'g2']),
      activities: Array.from({ length: integerFrom(random, 1, 3) }, (_unused, a) => ({
        id: `a${a}`,
        cap: cap(),
        stages: random() < 0.5,
        criteria: Array.from({ length: integerFrom(random, 1, 3) }, (_none, k) => criteria(`k${k}`)),
      })),
    })),
  });
}

/** Repeatable random numbers from 0 up to 1 (mulberry32). */
export function seededRandom(seed) {
  let state = seed;
  return () => {
    state = (state + 0x6d2b79f5) | 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}
