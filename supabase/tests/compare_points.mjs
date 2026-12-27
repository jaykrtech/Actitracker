// Checks the points calculation in SQL (008_points.sql) against
//   1. the hand-worked results in points_fixtures.json, and
//   2. the JavaScript version (frontend/src/points/points.js), for the same
//      cases and for random students from a fixed seed.
// Run through run.sh:
//   node compare_points.mjs sql | psql ... | node compare_points.mjs check
import { deepStrictEqual } from 'node:assert';
import { readFileSync } from 'node:fs';
import { prepareRules } from '../../frontend/src/points/points.js';
import {
  fixtureRuleRows, fullAnswer, integerFrom, pickFrom, randomRules, seededRandom, toExpected, toSubmission,
} from '../../frontend/src/points/testSupport.js';

const SEED = 20261227;
const RANDOM_STUDENTS = 600;
const RANDOM_RULE_SETS = 30;

const fixtures = JSON.parse(readFileSync(new URL('./points_fixtures.json', import.meta.url), 'utf8'));

// ---- the same cases in both steps ----

const activityOf = (rule) => rule.split('/').slice(0, 2).join('/');

function randomSubmissions(random, rules) {
  const typeOf = new Map(rules.criteria.map((k) => [`${k.category_id}/${k.activity_id}/${k.id}`, k.point_type]));
  const paths = [...typeOf.keys()];
  // A few favourites, so that caps fill up and stages meet.
  const favourites = Array.from({ length: 4 }, () => pickFrom(random, paths));
  // Few moments and tiny differences, so that ties are common. The first two
  // are the same moment when their time zones are 5:30 apart.
  const moment = () => pickFrom(random, ['2025-01-10T04:30:00', '2025-01-10T10:00:00', '2025-02-28T23:59:59'])
    + pickFrom(random, ['', '', '.000001', '.000002', '.0001', '.12', '.119999', '.120001', '.999999'])
    + pickFrom(random, ['+00:00', '+05:30']);

  const list = Array.from({ length: integerFrom(random, 0, 25) }, (_, i) => {
    const rule = pickFrom(random, random() < 0.7 ? favourites : paths);
    const status = pickFrom(random, [
      'approved', 'approved', 'approved', 'approved', 'pending', 'pending', 'on_hold', 'rejected', 'withdrawn']);
    return {
      id: i + 1,
      rule: random() < 0.04 ? pickFrom(random, ['gone/a0/k0', `${rule.split('/')[0]}/gone/k0`, `${rule}x`]) : rule,
      at: moment(),
      created: moment(),
      status,
      awarded: status === 'approved' ? integerFrom(random, 1, 250) / 10 : undefined,
      claimed_points: random() < 0.5 ? integerFrom(random, 0, 250) / 10 : null,
      units: typeOf.get(rule) === 'perUnit' ? pickFrom(random, [1, 2, 3, 7, 12, 38999, 1000000000]) : null,
    };
  });
  // Links go to earlier and later submissions, so loops happen. A few go to
  // another activity or to nothing.
  for (const s of list) {
    if (random() < 0.5) {
      const others = list.filter((o) => o !== s && (random() < 0.05 || activityOf(o.rule) === activityOf(s.rule)));
      s.replaces = pickFrom(random, others)?.id ?? 777;
    }
  }
  return list.map(toSubmission);
}

function allCases() {
  const random = seededRandom(SEED);
  const ruleRows = fixtureRuleRows(fixtures);
  const cases = fixtures.cases.map((c) => ({
    name: c.name, rules: c.rules, entryType: c.entry_type ?? 'regular',
    submissions: c.submissions.map(toSubmission), expected: c.expected,
  }));
  for (let i = 0; i < RANDOM_RULE_SETS; i += 1) ruleRows[`random ${i}`] = randomRules(random, 9100 + i);
  for (let i = 0; i < RANDOM_STUDENTS; i += 1) {
    const rules = i % 4 === 0 ? 'v1' : `random ${i % RANDOM_RULE_SETS}`;
    cases.push({
      name: `random student ${i} (seed ${SEED}, rules ${rules})`, rules,
      entryType: pickFrom(random, ['regular', 'lateral', null]),
      submissions: randomSubmissions(random, ruleRows[rules]),
    });
  }
  return { ruleRows, cases };
}

// ---- step 1: print SQL ----

function printSql({ ruleRows, cases }) {
  const literal = (value) => `$json$${JSON.stringify(value)}$json$`;
  const out = ['begin;'];
  for (const [name, { set, ...tables }] of Object.entries(ruleRows)) {
    if (name === 'v1') continue; // seeded by migration 006
    out.push(`insert into public.rule_sets (version, label, regular_target, lateral_target)
      values (${set.version}, 'Test', ${set.regular_target}, ${set.lateral_target});`);
    for (const table of ['groups', 'categories', 'activities', 'criteria']) {
      out.push(`insert into public.rule_${table}
        select * from jsonb_populate_recordset(null::public.rule_${table}, ${literal(tables[table])});`);
    }
  }
  out.push('create temp table cases (n integer, version integer, entry_type text, list public.submissions[]);');
  cases.forEach((c, n) => {
    out.push(`insert into cases
      select ${n}, ${ruleRows[c.rules].set.version}, ${c.entryType ? `'${c.entryType}'` : 'null'}, coalesce(array_agg(s), '{}')
      from jsonb_populate_recordset(null::public.submissions, ${literal(c.submissions)}) s;`);
  });
  out.push(`select jsonb_build_object(
      'n', c.n,
      'results', (select coalesce(jsonb_agg(to_jsonb(r)), '[]') from public.points_results(c.version, c.list) r),
      'totals', public.points_totals(c.version, c.entry_type, c.list),
      'if_approved', (
        select coalesce(sum(r.counted), 0)
        from public.points_results(c.version, public.points_with_pending(c.version, c.list)) r),
      'ceilings', (
        select coalesce(jsonb_object_agg(s.id,
          public.points_ceiling(c.version, s.category_id, s.activity_id, s.criteria_id, s.units)), '{}')
        from unnest(c.list) s),
      'gains', (
        select coalesce(jsonb_object_agg(s.id, to_jsonb(g)), '{}')
        from unnest(c.list) s
        cross join lateral public.points_gain(c.version, c.list, s.id) g
        where s.status <> 'approved'))
    from cases c order by c.n;`);
  out.push('rollback;');
  process.stdout.write(`${out.join('\n')}\n`);
}

// ---- step 2: check what the database answered ----

function check({ ruleRows, cases }) {
  const lines = readFileSync(0, 'utf8').split('\n').filter((line) => line.trim() !== '');
  const rules = Object.fromEntries(Object.entries(ruleRows).map(([name, rows]) => [name, prepareRules(rows)]));
  const problems = [];
  const same = (got, want, label) => {
    try {
      deepStrictEqual(got, want);
    } catch (error) {
      problems.push(`${label}\n${error.message}`);
    }
  };
  const seen = {};
  const count = (kind) => { seen[kind] = (seen[kind] ?? 0) + 1; };

  if (lines.length !== cases.length) problems.push(`expected ${cases.length} answers, got ${lines.length}`);
  lines.forEach((line, i) => {
    const { n, ...sql } = JSON.parse(line);
    const c = cases[i];
    same(n, i, 'the answers are out of order');
    // Only SQL knows the academic years; 008_points.test.sql checks them.
    delete sql.totals.by_year;
    delete sql.totals.outside_years;

    if (c.expected) same(toExpected(sql, c.expected), c.expected, `SQL differs from the hand-worked result: ${c.name}`);
    same(sql, fullAnswer(c.submissions, rules[c.rules], c.entryType), `SQL and JavaScript differ: ${c.name}`);

    if (c.expected) return;
    for (const r of sql.results) {
      count(r.status);
      if (r.status === 'partial' || r.status === 'excess') r.reasons.forEach((reason) => count(`${reason.split(' ')[0]} cap`));
    }
    Object.values(sql.gains).filter((g) => g.capped).forEach(() => count('gain 0 by a cap'));
  });

  // A random test that never meets a rule proves nothing about it.
  for (const kind of [
    'counted', 'partial', 'excess', 'superseded', 'invalid', 'Activity cap', 'Category cap', 'Group cap', 'gain 0 by a cap']) {
    if (!(seen[kind] >= 50)) problems.push(`the random students gave only ${seen[kind] ?? 0} x ${kind}`);
  }

  if (problems.length > 0) {
    console.error(`FAILED: ${problems.length} problem(s) in the points calculation. The first ones:\n${problems.slice(0, 3).join('\n\n')}`);
    process.exit(1);
  }
  console.log(`ok - SQL matches ${fixtures.cases.length} hand-worked cases`);
  console.log(`ok - SQL and JavaScript agree on ${RANDOM_STUDENTS} random students`);
  console.log(`     (${Object.entries(seen).map(([kind, times]) => `${times} ${kind}`).join(', ')})`);
}

const step = process.argv[2];
if (step === 'sql') printSql(allCases());
else if (step === 'check') check(allCases());
else throw new Error('Usage: compare_points.mjs sql|check');
