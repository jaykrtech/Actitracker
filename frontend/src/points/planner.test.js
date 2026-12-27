import { describe, expect, it } from 'vitest';
import { evaluateSubmissions, prepareRules, submissionCeiling } from './points.js';
import { planToTarget } from './planner.js';
import {
  integerFrom, pickFrom, randomRules, rulesToRows, seededRandom, toSubmission, v1Rows,
} from './testSupport.js';

const v1 = prepareRules(v1Rows());

const plan = (rules, submissions, target, skip) =>
  planToTarget({ rules, totals: evaluateSubmissions(submissions, rules).totals, target, skip });
const approved = (list) => list.map(([rule, awarded], i) => toSubmission({ id: i + 1, rule, at: '2025-01-01', awarded }));
const idOf = (step) => `${step.category_id}/${step.activity_id}/${step.criteria_id}`;
const short = (result) => result.steps.map((s) => [idOf(s), s.units, s.points_up_to, s.counts]);
const onlyCategory = (id) => v1.categories.map((c) => c.id).filter((other) => other !== id);

describe('on the real rules', () => {
  it('a new student needs five full categories, the first ones in the rulebook that give 20', () => {
    const result = plan(v1, [], 100);
    // 17 categories of 20 and one of 5.
    expect(result).toMatchObject({ reached: false, possible: true, highest: 345, total: 100 });
    expect(short(result)).toEqual([
      ['nss_clubs/blood_donation/more_than_once_year', null, 20, 20],
      ['professional_bodies/leadership/chair_secretary_treasurer', null, 20, 20],
      ['fest_phaseshift/phaseshift_role/core', null, 20, 20],
      ['fest_utsav/utsav_role/core', null, 20, 20],
      ['publications/publication/wos_scopus_journal_published', null, 20, 20],
    ]);
  });

  it('counts only the room left', () => {
    // NSS has 14 of 20, so it can give only 6 of the 10 that are missing.
    const list = approved([['nss_clubs/other_club_activity/certified', 14]]);
    expect(short(plan(v1, list, 24, onlyCategory('nss_clubs').filter((id) => id !== 'professional_bodies')))).toEqual([
      ['professional_bodies/leadership/chair_secretary_treasurer', null, 20, 20]]);
    // With a seminar of at most 5 points it takes both: 14 + 6 + 5 = 25.
    const two = plan(v1, list, 24, onlyCategory('nss_clubs').filter((id) => id !== 'dept_seminar_organizing'));
    expect(two).toMatchObject({ possible: true, highest: 25, total: 25 });
    expect(short(two)).toEqual([
      ['nss_clubs/blood_donation/once_semester', null, 10, 6], ['dept_seminar_organizing/organizer/certified', null, 5, 5]]);
  });

  it('asks for the smallest number of units that is enough', () => {
    const only = (id, target) => short(plan(v1, [], target, onlyCategory(id)));
    // 2 points a day: 7 days give 14, 8 give 16.
    expect(only('health', 15)).toEqual([['health/walkathon/per_day', 8, 16, 16]]);
    expect(only('health', 20)).toEqual([['health/walkathon/per_day', 10, 20, 20]]);
    expect(only('sponsorship', 3.8)).toEqual([['sponsorship/sponsorship/per_rupee', 38000, 3.8, 3.8]]);
    // 5 points a year: 1 year is enough for 1 point.
    expect(only('class_representative', 1)).toEqual([['class_representative/class_rep/per_year', 1, 5, 5]]);
  });

  it('leaves out what the student wants to skip: a category, an activity or a criteria', () => {
    expect(short(plan(v1, [], 20, ['nss_clubs/blood_donation', 'nss_clubs/book_drive/coordinator_4plus']))[0][0]).toBe('nss_clubs/indec/once_year');
    expect(short(plan(v1, [], 20, ['nss_clubs', 'professional_bodies']))[0][0]).toBe('fest_phaseshift/phaseshift_role/core');
  });

  it('says so when the target is reached or not possible', () => {
    const list = approved([['fest_utsav/utsav_role/core', 20]]);
    expect(plan(v1, list, 20)).toMatchObject({ reached: true, possible: true, total: 20, steps: [] });
    expect(plan(v1, list, 15)).toMatchObject({ reached: true, possible: true, total: 20, steps: [] });
    // Only health is left: 20 + 20.
    expect(plan(v1, list, 75, onlyCategory('health'))).toEqual({ reached: false, possible: false, highest: 40, total: 20, steps: [] });
  });
});

it('respects a group cap and never suggests a retired criteria', () => {
  const category = (id, criteria) => ({ id, cap: 20, group_id: 'g', activities: [{ id: 'act', cap: 20, criteria }] });
  const rules = prepareRules(rulesToRows({
    version: 5,
    groups: [{ id: 'g', cap: 30 }],
    categories: [
      category('a', [{ id: 'gone', points: 20, retired: true }, { id: 'some', points: 12 }]),
      category('b', [{ id: 'full', points: 20 }]),
    ],
  }));
  // Two categories of 20, but only 30 together.
  expect(plan(rules, [], 31)).toEqual({ reached: false, possible: false, highest: 30, total: 0, steps: [] });
  // 12 + 20 is 32, of which 30 count.
  expect(short(plan(rules, [], 30))).toEqual([['a/act/some', null, 12, 12], ['b/act/full', null, 20, 18]]);
});

// ---- against trying everything ----

const TRY_UP_TO = 5;

function smallCase(random, version) {
  for (;;) {
    const rows = randomRules(random, version, { categories: 3, maxCap: 12 });
    const paths = rows.criteria.map((k) => `${k.category_id}/${k.activity_id}/${k.id}`);
    const skip = random() < 0.3 ? [pickFrom(random, [paths[0], paths[0].split('/').slice(0, 2).join('/'), 'c1'])] : [];
    const rules = prepareRules(rows);
    const retired = (table, test) => rows[table].find(test).retired;
    const items = rules.categories.flatMap((c) => c.activities.flatMap((a) => a.criteria.map((k) => ({
      id: `${c.id}/${a.id}/${k.id}`, criteria: k,
      out: retired('categories', (r) => r.id === c.id) || retired('activities', (r) => r.id === a.id && r.category_id === c.id) || k.retired
        || skip.some((s) => `${c.id}/${a.id}/${k.id}/`.startsWith(`${s}/`)),
    })))).filter((item) => !item.out);
    if (items.length > 0 && items.length <= 8) return { rows, rules, paths, skip, items };
  }
}

// The new work as submissions, so that points.js decides what it is worth.
const asSubmission = (id, criteria, units, i) => {
  const s = toSubmission({ id: 100 + i, rule: id, at: '2026-01-01', units });
  return { ...s, awarded_points: null, units: criteria.point_type === 'perUnit' ? units : null };
};
const withCeiling = (rules) => (s) => ({ ...s, awarded_points: submissionCeiling(s, rules) });

function tryEverything({ rules, items }, existing, target) {
  const full = items.map((item) => withCeiling(rules)(asSubmission(item.id, item.criteria, 1000000000, 0)));
  const total = (chosen) => evaluateSubmissions(
    [...existing, ...chosen.map((n, i) => ({ ...full[n], id: `new ${i}` }))], rules).totals.counted;
  const search = (chosen, size) => {
    if (chosen.length === size) return total(chosen) >= target ? chosen : null;
    for (let n = chosen.at(-1) ?? 0; n < items.length; n += 1) {
      const found = search([...chosen, n], size);
      if (found) return found;
    }
    return null;
  };
  // Every criteria often enough to fill any cap: 25 x 0.5 is more than 12.
  const highest = total(items.flatMap((_, n) => Array(25).fill(n)));
  for (let size = 0; size <= TRY_UP_TO; size += 1) {
    const found = search([], size);
    if (found) return { highest, first: found.map((n) => items[n].id) };
  }
  return { highest, first: null };
}

describe('compared with trying everything on small random rules', () => {
  const random = seededRandom(37);
  const seen = { reached: 0, impossible: 0, planned: 0, several: 0, units: 0, groupLimits: 0 };

  it('finds the fewest submissions, the first plan in rulebook order, and breaks no cap', () => {
    for (let n = 0; n < 500; n += 1) {
      const one = smallCase(random, 1000 + n);
      const { rows, rules, paths, skip } = one;
      const existing = Array.from({ length: integerFrom(random, 0, 4) }, (_, i) =>
        toSubmission({ id: i + 1, rule: pickFrom(random, paths), at: '2025-01-01', awarded: integerFrom(random, 1, 80) / 10 }));
      const { totals } = evaluateSubmissions(existing, rules);
      const target = integerFrom(random, 1, 45);
      const result = planToTarget({ rules, totals, target, skip });
      const label = `case ${n}`;
      const wanted = tryEverything(one, existing, target);

      expect(result.highest, label).toBe(wanted.highest);
      expect(result.possible, label).toBe(wanted.highest >= target);
      expect(result.reached, label).toBe(totals.counted >= target);
      if (result.reached || !result.possible) {
        expect(result.steps, label).toEqual([]);
        seen[result.reached ? 'reached' : 'impossible'] += 1;
        continue;
      }
      // Never null here: no plan in these cases is too long to be compared.
      expect(result.steps.map(idOf), label).toEqual(wanted.first);
      seen.planned += 1;
      seen.several += Number(result.steps.length > 1);

      // The calculation of task 1 agrees with every number in the plan.
      const criteriaOf = (s) => rows.criteria.find((k) => `${k.category_id}/${k.activity_id}/${k.id}` === idOf(s));
      const evaluate = (steps) => evaluateSubmissions([
        ...existing,
        ...steps.map((s, i) => withCeiling(rules)(asSubmission(idOf(s), criteriaOf(s), s.units, i))),
      ], rules);
      const after = evaluate(result.steps);
      expect(after.totals.counted, label).toBe(result.total);
      expect(after.totals.counted, label).toBeGreaterThanOrEqual(target);
      expect(after.results.slice(existing.length).map((r) => [r.raw, r.counted]), label)
        .toEqual(result.steps.map((s) => [s.points_up_to, s.counts]));

      // What the plan promises fits under every cap.
      const promised = (test) => result.steps.filter(test).reduce((sum, s) => sum + Math.round(s.counts * 10), 0);
      const fits = (cap, counted, test) =>
        expect(Math.round(counted * 10) + promised(test), label).toBeLessThanOrEqual(cap * 10);
      for (const a of rows.activities) {
        fits(a.cap, totals.by_activity[`${a.category_id}/${a.id}`], (s) => s.category_id === a.category_id && s.activity_id === a.id);
      }
      for (const c of rows.categories) fits(c.cap, totals.by_category[c.id], (s) => s.category_id === c.id);
      for (const g of rows.groups) {
        const inGroup = (s) => rows.categories.find((c) => c.id === s.category_id).group_id === g.id;
        fits(g.cap, totals.by_group[g.id], inGroup);
        seen.groupLimits += Number(after.totals.by_group[g.id] === g.cap && totals.by_group[g.id] < g.cap);
      }

      // One unit less anywhere is not enough, or not allowed.
      result.steps.forEach((s, i) => {
        if (s.units === null) return;
        seen.units += 1;
        expect(s.units, label).toBeGreaterThanOrEqual(criteriaOf(s).min_units);
        if (s.units === criteriaOf(s).min_units) return;
        const less = result.steps.with(i, { ...s, units: s.units - 1 });
        expect(evaluate(less).totals.counted, label).toBeLessThan(target);
      });
    }
  }, 60000);

  it('met every kind of case', () => {
    for (const [kind, times] of Object.entries(seen)) expect(times, kind).toBeGreaterThanOrEqual(10);
  });
});

it('is quick on the real rules', () => {
  const time = (target) => {
    const start = performance.now();
    const { steps } = plan(v1, [], target);
    return [steps.length, performance.now() - start];
  };
  const [steps, took] = time(100);
  const [allSteps, tookAll] = time(345);
  console.info(`time - plan to 100: ${steps} steps, ${took.toFixed(1)} ms. To 345, every cap full: ${allSteps} steps, ${tookAll.toFixed(1)} ms`);
  expect([steps, allSteps]).toEqual([5, 18]);
  // Loose on purpose: it catches a calculation that became many times slower.
  expect(took + tookAll).toBeLessThan(2000);
});
