import { describe, expect, it } from 'vitest';
import fixtures from '../../../supabase/tests/points_fixtures.json';
import { evaluateSubmissions, prepareRules, submissionGain, timestampKey } from './points.js';
import { fixtureRuleRows, fullAnswer, testId, toExpected, toSubmission, v1Rows } from './testSupport.js';

const rules = Object.fromEntries(Object.entries(fixtureRuleRows(fixtures)).map(([name, rows]) => [name, prepareRules(rows)]));

describe('shared fixtures (also run against SQL by supabase/tests/run.sh)', () => {
  it('has the 16 cases of RULES.md section 6', () => {
    const numbers = fixtures.cases.map((c) => /^RULES (\d+)/.exec(c.name)?.[1]).filter(Boolean).map(Number);
    expect([...new Set(numbers)]).toEqual(Array.from({ length: 16 }, (_, i) => i + 1));
  });

  it.each(fixtures.cases.map((c) => [c.name, c]))('%s', (_name, c) => {
    const answer = fullAnswer(c.submissions.map(toSubmission), rules[c.rules], c.entry_type);
    expect(toExpected(answer, c.expected)).toEqual(c.expected);
  });

  it('gives the same results for the list in reverse', () => {
    for (const c of fixtures.cases) {
      const answer = fullAnswer(c.submissions.map(toSubmission).reverse(), rules[c.rules], c.entry_type);
      expect(toExpected(answer, c.expected), c.name).toEqual(c.expected);
    }
  });
});

describe('prepareRules', () => {
  it('refuses rows of another version', () => {
    const rows = v1Rows();
    rows.criteria[3].rule_set_version = 2;
    expect(() => prepareRules(rows)).toThrow('criteria: a row belongs to rule version 2, not 1');
  });

  it('sorts by display_order, whatever the order of the rows', () => {
    const rows = v1Rows();
    const reversed = { ...rows, categories: [...rows.categories].reverse(), activities: [...rows.activities].reverse(), criteria: [...rows.criteria].reverse() };
    expect(prepareRules(reversed).categories).toEqual(prepareRules(rows).categories);
  });
});

describe('timestampKey', () => {
  it('reads every way the database writes a moment', () => {
    // 10 January 2025 is day 20098 after 1 January 1970; 04:30 is second 16200.
    const second = 20098 * 86400 + 16200;
    expect(timestampKey('2025-01-10T04:30:00+00:00')).toEqual([second, 0]);
    expect(timestampKey('2025-01-10T04:30:00Z')).toEqual([second, 0]);
    expect(timestampKey('2025-01-10 10:00:00.12+05:30')).toEqual([second, 120000]);
    expect(timestampKey('2025-01-09 23:30:00.000001-05')).toEqual([second, 1]);
  });

  it('puts missing and unreadable values last', () => {
    for (const value of [null, undefined, '', 'soon', '2025-13-01T00:00:00Z']) {
      expect(timestampKey(value)).toEqual([Infinity, 0]);
    }
  });
});

describe('submissionGain', () => {
  const list = [
    toSubmission({ id: 1, rule: 'patents/patent/filed', at: '2025-01-01', awarded: 10 }),
    toSubmission({ id: 2, rule: 'patents/patent/filed', at: '2025-01-01', status: 'pending' }),
  ];

  it('refuses an approved or unknown submission', () => {
    expect(() => submissionGain(testId(1), list, rules.v1)).toThrow('already approved');
    expect(() => submissionGain(testId(9), list, rules.v1)).toThrow('not in the list');
  });

  it('does not change its input', () => {
    const before = structuredClone(list);
    submissionGain(testId(2), list, rules.v1);
    expect(list).toEqual(before);
  });
});

it('is quick for one student with 200 submissions and for 40 with 30 each', () => {
  const rows = v1Rows();
  const student = (count) => Array.from({ length: count }, (_, i) => {
    const k = rows.criteria[i % rows.criteria.length];
    return toSubmission({
      id: i + 1, rule: `${k.category_id}/${k.activity_id}/${k.id}`, at: `2025-01-${String((i % 28) + 1).padStart(2, '0')}`, awarded: 5, replaces: i,
    });
  });
  const time = (work) => {
    const start = performance.now();
    work();
    return performance.now() - start;
  };
  const one = student(200);
  const many = Array.from({ length: 40 }, () => student(30));
  const tookOne = time(() => evaluateSubmissions(one, rules.v1));
  const tookMany = time(() => many.forEach((list) => evaluateSubmissions(list, rules.v1)));
  console.info(`time - 1 student with 200: ${tookOne.toFixed(1)} ms, 40 students with 30: ${tookMany.toFixed(1)} ms`);
  // Loose on purpose: it catches a calculation that became many times slower.
  expect(tookOne + tookMany).toBeLessThan(2000);
});

it('accepts awarded points as text, as some clients return numeric columns', () => {
  const list = [toSubmission({ id: 1, rule: 'sponsorship/sponsorship/per_rupee', at: '2025-01-01', awarded: '3.80' })];
  expect(evaluateSubmissions(list, rules.v1).totals.counted).toBe(3.8);
});
