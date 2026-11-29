import { describe, it, expect } from 'vitest';
import rules from './rulesData.js';
import {
  evaluateEntries,
  findCriteria,
  getRawPoints,
  scalePointsPerUnit,
  toTenths,
} from './engine.js';

let seq = 0;
// Builds an entry with snake_case fields like a Supabase row.
function entry(category_id, activity_id, criteria_id, extra = {}) {
  seq += 1;
  return {
    id: `e${seq}`,
    category_id,
    activity_id,
    criteria_id,
    event_name: `Event ${seq}`,
    points: null,
    units: null,
    event_datetime: `2025-01-${String(seq % 28 + 1).padStart(2, '0')}T10:00:00Z`,
    created_at: `2025-06-01T00:00:${String(seq % 60).padStart(2, '0')}Z`,
    supersedes_id: null,
    ...extra,
  };
}

const blood = (criteria, extra) => entry('nss_clubs', 'blood_donation', criteria, extra);
const pub = (criteria, extra) => entry('publications', 'publication', criteria, extra);
const run = (entries, r = rules, target = 100) => evaluateEntries(entries, r, { target });

// Small fixture rules for retired items and group caps.
function fixtureRules({ group = null, retired = false } = {}) {
  const cat = (id, g) => ({
    id,
    label: `Cat ${id}`,
    cap: 20,
    group: g,
    activities: [
      {
        id: 'act',
        label: `Act ${id}`,
        cap: 20,
        stages: false,
        criteria: [
          { id: 'full', label: 'Full', type: 'fixed', points: 20, ...(retired ? { retired: true } : {}) },
        ],
      },
    ],
  });
  return {
    categories: ['a', 'b', 'c', 'd'].map((id) => cat(id, group)),
    groups: { college: { label: 'College', cap: 60 } },
    targets: { regular: 100, lateral: 75 },
    yearlyMinimum: 30,
  };
}

describe('RULES.md section 6 tests', () => {
  it('1. fixed criteria fills in the correct points; assessed above max is rejected', () => {
    const fixedEntry = blood('once_semester', { points: 99 }); // stored value ignored
    expect(getRawPoints(fixedEntry, rules)).toEqual({ raw: 10, error: null });

    const ok = entry('teaching_govt_school', 'teaching', 'certified', { points: '12' });
    expect(getRawPoints(ok, rules).raw).toBe(12);

    const tooHigh = entry('teaching_govt_school', 'teaching', 'certified', { points: 21 });
    const r = run([tooHigh]);
    expect(r.results[tooHigh.id].status).toBe('invalid');
    expect(r.results[tooHigh.id].counted).toBe(0);
    expect(r.totals.counted).toBe(0);
  });

  it('2. activity cap: blood donation 10 + 20 gives counted 10 + 10, the second partial', () => {
    const a = blood('once_semester', { event_datetime: '2025-01-01T10:00:00Z' });
    const b = blood('more_than_once_year', { event_datetime: '2025-02-01T10:00:00Z' });
    const r = run([a, b]);
    expect(r.results[a.id]).toMatchObject({ status: 'counted', counted: 10, excess: 0 });
    expect(r.results[b.id]).toMatchObject({ status: 'partial', raw: 20, counted: 10, excess: 10 });
    expect(r.results[b.id].reasons[0]).toContain('Activity "Blood donation" maximum is 20; 10 already counted');
  });

  it('3. category cap: blood donation 20 + INDEC 20 gives 20 + 0, the second excess with a category reason', () => {
    const a = blood('more_than_once_year', { event_datetime: '2025-01-01T10:00:00Z' });
    const b = entry('nss_clubs', 'indec', 'once_year', { event_datetime: '2025-02-01T10:00:00Z' });
    const r = run([a, b]);
    expect(r.results[a.id].counted).toBe(20);
    expect(r.results[b.id]).toMatchObject({ status: 'excess', counted: 0, excess: 20 });
    expect(r.results[b.id].reasons.join(' ')).toContain(
      'Category "NSS & club activities" maximum is 20; 20 already counted before this entry.',
    );
    expect(r.totals.counted).toBe(20);
    expect(r.totals.excess).toBe(20);
  });

  it('4. separate categories do not share caps: PHASESHIFT core 20 + UTSAV core 20 = 40 counted', () => {
    const a = entry('fest_phaseshift', 'phaseshift_role', 'core');
    const b = entry('fest_utsav', 'utsav_role', 'core');
    const r = run([a, b]);
    expect(r.totals.counted).toBe(40);
    expect(r.results[a.id].status).toBe('counted');
    expect(r.results[b.id].status).toBe('counted');
  });

  it('5. publications and patents are separate: 20 + 20 = 40 counted', () => {
    const a = pub('wos_scopus_journal_published');
    const b = entry('patents', 'patent', 'granted');
    const r = run([a, b]);
    expect(r.totals.counted).toBe(40);
    expect(r.totals.byCategory.publications).toBe(20);
    expect(r.totals.byCategory.patents).toBe(20);
  });

  it('6. upgrade chain: journal submitted 10, then published 20 superseding it, gives 0 (superseded) + 20', () => {
    const sub = pub('wos_scopus_journal_submitted', { event_datetime: '2025-01-01T10:00:00Z' });
    const done = pub('wos_scopus_journal_published', {
      event_datetime: '2025-03-01T10:00:00Z',
      supersedes_id: sub.id,
    });
    const r = run([sub, done]);
    expect(r.results[sub.id]).toMatchObject({ status: 'superseded', counted: 0 });
    expect(r.results[sub.id].reasons[0]).toBe(`Replaced by a higher stage: "${done.event_name}"`);
    expect(r.results[done.id]).toMatchObject({ status: 'counted', counted: 20 });
    expect(r.totals.counted).toBe(20);
  });

  it('7. supersedes_id to an unknown id, a different activity, or a non-stages activity is ignored', () => {
    // unknown id
    const a = pub('wos_scopus_journal_submitted', { supersedes_id: 'does-not-exist' });
    // different activity (patent -> publication)
    const p = pub('other_published');
    const pt = entry('patents', 'patent', 'filed', { supersedes_id: p.id });
    // non-stages activity (blood donation)
    const b1 = blood('once_semester');
    const b2 = blood('once_semester', { supersedes_id: b1.id });
    const r = run([a, p, pt, b1, b2]);
    expect(r.results[a.id]).toMatchObject({ status: 'counted', counted: 10 });
    expect(r.results[p.id]).toMatchObject({ status: 'counted', counted: 5 });
    expect(r.results[pt.id]).toMatchObject({ status: 'counted', counted: 10 });
    expect(r.results[b1.id]).toMatchObject({ status: 'counted', counted: 10 });
    expect(r.results[b2.id]).toMatchObject({ status: 'counted', counted: 10 });
  });

  it('8. branching: two entries superseding the same entry form one group; only the highest counts', () => {
    const base = pub('wos_scopus_journal_submitted');
    const conf = pub('scopus_conference_published', { supersedes_id: base.id }); // 15
    const journal = pub('wos_scopus_journal_published', { supersedes_id: base.id }); // 20
    const r = run([base, conf, journal]);
    expect(r.results[journal.id]).toMatchObject({ status: 'counted', counted: 20 });
    expect(r.results[base.id].status).toBe('superseded');
    expect(r.results[conf.id].status).toBe('superseded');
    expect(r.totals.counted).toBe(20);
  });

  it('9. deleting the head makes the next-highest entry in the group counted', () => {
    const sub = pub('wos_scopus_journal_submitted');
    const conf = pub('scopus_conference_published', { supersedes_id: sub.id });
    const journal = pub('wos_scopus_journal_published', { supersedes_id: conf.id });
    expect(run([sub, conf, journal]).results[journal.id].status).toBe('counted');
    // head deleted: absent from the input
    const r = run([sub, conf]);
    expect(r.results[conf.id]).toMatchObject({ status: 'counted', counted: 15 });
    expect(r.results[sub.id].status).toBe('superseded');
    expect(r.totals.counted).toBe(15);
  });

  it('10. a retired criteria still counts for an existing entry', () => {
    const r = fixtureRules({ retired: true });
    const e = entry('a', 'act', 'full');
    const out = run([e], r);
    expect(out.results[e.id]).toMatchObject({ status: 'counted', counted: 20 });
  });

  it('11. blood donation (no stages): two "once in a semester" entries give 10 + 10 = 20 counted', () => {
    const a = blood('once_semester');
    const b = blood('once_semester', { supersedes_id: a.id });
    const r = run([a, b]);
    expect(r.results[a.id].counted).toBe(10);
    expect(r.results[b.id].counted).toBe(10);
    expect(r.totals.counted).toBe(20);
  });

  it('12. order: caps are used up in event-date order, not insertion order', () => {
    const late = blood('more_than_once_year', { event_datetime: '2025-06-01T10:00:00Z' });
    const early = blood('more_than_once_year', { event_datetime: '2025-01-01T10:00:00Z' });
    const r = run([late, early]); // inserted late first
    expect(r.results[early.id]).toMatchObject({ status: 'counted', counted: 20 });
    expect(r.results[late.id]).toMatchObject({ status: 'excess', counted: 0 });
  });

  it('13. perUnit: 12 walkathon days = raw 24 / counted 20 / excess 4; CR 2 years = 10; sponsorship 38,000 and 38,999 = 3.8', () => {
    const walk = entry('health', 'walkathon', 'per_day', { units: 12 });
    const cr = entry('class_representative', 'class_rep', 'per_year', { units: '2' });
    const s1 = entry('sponsorship', 'sponsorship', 'per_rupee', { units: 38000 });
    const s2 = entry('sponsorship', 'sponsorship', 'per_rupee', { units: '38999' });
    const r = run([walk, cr, s1, s2]);
    expect(r.results[walk.id]).toMatchObject({ status: 'partial', raw: 24, counted: 20, excess: 4 });
    expect(r.results[cr.id]).toMatchObject({ status: 'counted', raw: 10, counted: 10 });
    expect(r.results[s1.id].raw).toBe(3.8);
    expect(r.results[s2.id].raw).toBe(3.8);
  });

  it('14. unknown category gives invalid, counted 0, and totals are unaffected', () => {
    const bad = entry('uncategorized', 'x', 'y', { points: 10 });
    const good = blood('once_semester');
    const r = run([bad, good]);
    expect(r.results[bad.id]).toMatchObject({ status: 'invalid', raw: 0, counted: 0, excess: 0 });
    expect(r.results[bad.id].reasons).toEqual(['Unknown category "uncategorized"']);
    expect(r.totals.counted).toBe(10);
    expect(r.totals.excess).toBe(0);
  });

  it('15. group cap: 4 categories x 20 in a 60 group gives 60 counted, the last 20 excess with a group reason', () => {
    const r = fixtureRules({ group: 'college' });
    const entries = ['a', 'b', 'c', 'd'].map((c, i) =>
      entry(c, 'act', 'full', { event_datetime: `2025-0${i + 1}-01T10:00:00Z` }),
    );
    const out = run(entries, r);
    expect(out.totals.counted).toBe(60);
    expect(out.totals.byGroup.college).toBe(60);
    expect(out.totals.excess).toBe(20);
    const last = out.results[entries[3].id];
    expect(last).toMatchObject({ status: 'excess', counted: 0, excess: 20 });
    expect(last.reasons.join(' ')).toContain('Group "College" maximum is 60; 60 already counted before this entry.');
  });

  it('16. the target does not cap: 120 valid points give counted 120 and remaining 0', () => {
    const cats = [
      ['nss_clubs', 'indec', 'once_year'],
      ['professional_bodies', 'leadership', 'chair_secretary_treasurer'],
      ['fest_phaseshift', 'phaseshift_role', 'core'],
      ['fest_utsav', 'utsav_role', 'core'],
      ['publications', 'publication', 'wos_scopus_journal_published'],
      ['patents', 'patent', 'granted'],
    ];
    const r = run(cats.map(([c, a, k]) => entry(c, a, k)));
    expect(r.totals.counted).toBe(120);
    expect(r.totals.remaining).toBe(0);
  });
});

describe('scaling', () => {
  it('17. pointsPerUnit 0.0001 scales to exactly 1 and step 0.1 to exactly 1 tenth', () => {
    expect(scalePointsPerUnit(0.0001)).toBe(1);
    expect(toTenths(0.1)).toBe(1);
    expect(toTenths(0.3)).toBe(3); // 0.1 * 3 style drift is absorbed
    expect(toTenths(3.8)).toBe(38);
  });
});

describe('getRawPoints edge cases', () => {
  const teach = (points) => entry('teaching_govt_school', 'teaching', 'certified', { points });
  const walk = (units) => entry('health', 'walkathon', 'per_day', { units });

  it('18. assessed: negative, non-multiple of 0.1, null and non-numeric are invalid', () => {
    expect(getRawPoints(teach(-1), rules).error).toBeTruthy();
    expect(getRawPoints(teach(1.25), rules).error).toBeTruthy();
    expect(getRawPoints(teach(null), rules).error).toBeTruthy();
    expect(getRawPoints(teach('abc'), rules).error).toBeTruthy();
  });

  it('19. assessed: 0 and 0.1 multiples are accepted; a valid 0-point entry is counted', () => {
    expect(getRawPoints(teach(7.5), rules).raw).toBe(7.5);
    expect(getRawPoints(teach(20), rules).raw).toBe(20);
    const e = teach(0);
    const r = run([e]);
    expect(r.results[e.id]).toMatchObject({ status: 'counted', raw: 0, counted: 0 });
  });

  it('20. perUnit: null, 0, negative and non-integer units are invalid; string integers work', () => {
    expect(getRawPoints(walk(null), rules).error).toBeTruthy();
    expect(getRawPoints(walk(0), rules).error).toBeTruthy();
    expect(getRawPoints(walk(-3), rules).error).toBeTruthy();
    expect(getRawPoints(walk(2.5), rules).error).toBeTruthy();
    expect(getRawPoints(walk('abc'), rules).error).toBeTruthy();
    expect(getRawPoints(walk('3'), rules).raw).toBe(6);
  });

  it('21. perUnit rounds down to the step: ₹9,999 gives 0.9, ₹10,000 gives 1, ₹1 gives 0', () => {
    const s = (u) => getRawPoints(entry('sponsorship', 'sponsorship', 'per_rupee', { units: u }), rules).raw;
    expect(s(9999)).toBe(0.9);
    expect(s(10000)).toBe(1);
    expect(s(1)).toBe(0);
  });

  it('22. unknown activity and criteria give specific errors', () => {
    expect(getRawPoints(entry('nss_clubs', 'nope', 'x'), rules).error).toBe(
      'Unknown activity "nope" in category "nss_clubs"',
    );
    expect(getRawPoints(entry('nss_clubs', 'indec', 'nope'), rules).error).toBe(
      'Unknown criteria "nope" in activity "indec"',
    );
  });
});

describe('findCriteria', () => {
  it('23. finds items by full key; same activity/criteria IDs in different categories are distinct', () => {
    const a = findCriteria(rules, 'teaching_govt_school', 'teaching', 'certified');
    const b = findCriteria(rules, 'teaching_online_ngo', 'teaching', 'certified');
    expect(a.error).toBeNull();
    expect(b.error).toBeNull();
    expect(a.category.id).not.toBe(b.category.id);
    expect(a.activity.label).toBe('Teaching');
    expect(b.activity.label).toBe('Online teaching');
  });

  it('24. missing parts are null with an error', () => {
    const r = findCriteria(rules, 'nope', 'a', 'b');
    expect(r).toMatchObject({ category: null, activity: null, criteria: null });
    expect(r.error).toBe('Unknown category "nope"');
  });
});

describe('stage groups and ordering edge cases', () => {
  it('25. a supersedes_id cycle and a self-link do not crash; one entry counts', () => {
    const a = pub('wos_scopus_journal_submitted', { id: 'a' });
    const b = pub('wos_scopus_journal_published', { id: 'b', supersedes_id: 'a' });
    a.supersedes_id = 'b';
    const self = entry('patents', 'patent', 'filed', { id: 'c', supersedes_id: 'c' });
    const r = run([a, b, self]);
    expect(r.results.b.status).toBe('counted');
    expect(r.results.a.status).toBe('superseded');
    expect(r.results.c.status).toBe('counted');
  });

  it('26. stage tie-break: equal raw goes to the later event, then later created_at, then larger id', () => {
    const base = { supersedes_id: null };
    const x = pub('other_published', { id: 'x', event_datetime: '2025-01-01T00:00:00Z', ...base });
    const y = pub('other_published', { id: 'y', event_datetime: '2025-02-01T00:00:00Z', supersedes_id: 'x' });
    expect(run([x, y]).results.y.status).toBe('counted');

    const sameDate = '2025-01-01T00:00:00Z';
    const p = pub('other_published', { id: 'p', event_datetime: sameDate, created_at: '2025-01-01T00:00:00Z' });
    const q = pub('other_published', {
      id: 'q',
      event_datetime: sameDate,
      created_at: '2025-01-02T00:00:00Z',
      supersedes_id: 'p',
    });
    expect(run([p, q]).results.q.status).toBe('counted');

    const m = pub('other_published', { id: 'm', event_datetime: sameDate, created_at: sameDate });
    const n = pub('other_published', { id: 'n', event_datetime: sameDate, created_at: sameDate, supersedes_id: 'm' });
    expect(run([m, n]).results.n.status).toBe('counted');
    expect(run([m, n]).results.m.status).toBe('superseded');
  });

  it('27. a superseded entry does not use up caps', () => {
    const sub = pub('wos_scopus_journal_submitted', { event_datetime: '2025-01-01T10:00:00Z' });
    const done = pub('wos_scopus_journal_published', {
      event_datetime: '2025-02-01T10:00:00Z',
      supersedes_id: sub.id,
    });
    const r = run([sub, done]);
    expect(r.totals.counted).toBe(20);
    expect(r.totals.excess).toBe(0);
  });

  it('28. when several caps limit at once, every limiting cap is named', () => {
    // dept_seminar_organizing has category cap 5 and activity cap 5 -> both limit.
    const a = entry('dept_seminar_organizing', 'organizer', 'certified', {
      points: 5,
      event_datetime: '2025-01-01T10:00:00Z',
    });
    const b = entry('dept_seminar_organizing', 'organizer', 'certified', {
      points: 3,
      event_datetime: '2025-02-01T10:00:00Z',
    });
    const r = run([a, b]);
    expect(r.results[b.id].status).toBe('excess');
    expect(r.results[b.id].reasons).toHaveLength(2);
    expect(r.results[b.id].reasons[0]).toMatch(/^Activity /);
    expect(r.results[b.id].reasons[1]).toMatch(/^Category /);
  });

  it('29. unparseable event dates sort last', () => {
    const bad = blood('more_than_once_year', { event_datetime: 'not a date' });
    const good = blood('more_than_once_year', { event_datetime: '2025-05-01T10:00:00Z' });
    const r = run([bad, good]);
    expect(r.results[good.id].status).toBe('counted');
    expect(r.results[bad.id].status).toBe('excess');
  });

  it('30. input order of entries does not change the result', () => {
    const list = [
      blood('once_semester', { event_datetime: '2025-01-01T10:00:00Z' }),
      blood('more_than_once_year', { event_datetime: '2025-02-01T10:00:00Z' }),
      entry('nss_clubs', 'indec', 'once_year', { event_datetime: '2025-03-01T10:00:00Z' }),
    ];
    const forward = run(list);
    const reversed = run([...list].reverse());
    expect(reversed).toEqual(forward);
  });
});

describe('totals', () => {
  it('31. missing target gives remaining null; remaining counts down to the target', () => {
    const e = blood('once_semester');
    expect(evaluateEntries([e], rules).totals.remaining).toBeNull();
    expect(run([e], rules, 100).totals.remaining).toBe(90);
    expect(run([e], rules, 75).totals.remaining).toBe(65);
  });

  it('32. totals list every category and group, with zeros when empty', () => {
    const r = run([]);
    expect(r.totals.counted).toBe(0);
    expect(r.totals.remaining).toBe(100);
    expect(Object.keys(r.totals.byCategory)).toHaveLength(rules.categories.length);
    expect(r.totals.byGroup).toEqual({ college: 0, ngo: 0 });
  });

  it('33. decimal points add up exactly: 3.8 + 3.8 = 7.6', () => {
    const a = entry('sponsorship', 'sponsorship', 'per_rupee', { units: 38000 });
    const b = entry('sponsorship', 'sponsorship', 'per_rupee', { units: 38999 });
    expect(run([a, b]).totals.counted).toBe(7.6);
  });
});
