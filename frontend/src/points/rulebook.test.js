import { describe, expect, it } from 'vitest';
import { evaluateSubmissions, prepareRules } from './points.js';
import { buildRulebook, searchRulebook } from './rulebook.js';
import { rulesToRows, toSubmission, v1Rows } from './testSupport.js';

const v1 = prepareRules(v1Rows());

const book = (rules, submissions = []) =>
  buildRulebook(rules, evaluateSubmissions(submissions.map(toSubmission), rules).totals);

const category = (rulebook, id) => rulebook.find((c) => c.id === id);
const upTo = (cat) => Object.fromEntries(cat.activities.flatMap((a) => a.criteria.map((k) => [`${a.id}/${k.id}`, k.up_to])));

// One category in a group of 12, one outside it, and retired items.
const small = prepareRules(rulesToRows({
  version: 7,
  groups: [{ id: 'g', label: 'Group G', cap: 12 }],
  categories: [
    { id: 'a', cap: 10, group_id: 'g', activities: [
      { id: 'p', cap: 6, criteria: [{ id: 'one', points: 5 }, { id: 'gone', points: 5, retired: true }] },
      { id: 'q', cap: 10, criteria: [{ id: 'one', points: 8 }] },
    ] },
    { id: 'b', cap: 10, group_id: 'g', activities: [{ id: 'p', cap: 10, criteria: [{ id: 'one', points: 10 }] }] },
    { id: 'c', cap: 10, activities: [
      { id: 'old', cap: 10, retired: true, criteria: [{ id: 'one', points: 5 }] },
      { id: 'empty', cap: 10, criteria: [{ id: 'gone', points: 5, retired: true }] },
      { id: 'units', cap: 10, criteria: [
        { id: 'each', point_type: 'perUnit', points_per_unit: 2, unit: 'days', min_units: 1, step: 1 },
      ] },
    ] },
    { id: 'd', cap: 10, retired: true, activities: [{ id: 'p', cap: 10, criteria: [{ id: 'one', points: 5 }] }] },
    { id: 'e', cap: 10, activities: [{ id: 'p', cap: 10, criteria: [{ id: 'gone', points: 5, retired: true }] }] },
  ],
}));

describe('buildRulebook', () => {
  it('shows the real rules in display order for a new student', () => {
    const rulebook = book(v1);
    expect(rulebook).toHaveLength(18);
    expect(rulebook[0]).toMatchObject({ id: 'nss_clubs', cap: 20, counted: 0, room_left: 20, full: false, group: null });
    expect(rulebook[17].id).toBe('sponsorship');
    // RULES.md section 4.
    expect(upTo(rulebook[0])).toEqual({
      'blood_donation/once_semester': 10,
      'blood_donation/more_than_once_year': 20,
      'book_drive/coordinator': 5,
      'book_drive/coordinator_4plus': 20,
      'indec/once_year': 20,
      'other_club_activity/certified': 20,
    });
    // Twenty points at most, however many days.
    expect(category(rulebook, 'health').activities[0].criteria[0]).toEqual({
      id: 'per_day', label: 'Per day walked', point_type: 'perUnit',
      points: null, points_per_unit: 2, unit: 'days', min_units: 1, up_to: 20,
    });
    expect(category(rulebook, 'dept_seminar_organizing')).toMatchObject({ cap: 5, room_left: 5 });
  });

  it('limits what the student would get to the room left, and puts full categories last', () => {
    const rulebook = book(v1, [
      { id: 1, rule: 'nss_clubs/indec/once_year', at: '2025-01-01', awarded: 20 },
      { id: 2, rule: 'fest_phaseshift/phaseshift_role/junior_event_coordinator', at: '2025-01-02', awarded: 14 },
      { id: 3, rule: 'sponsorship/sponsorship/per_rupee', at: '2025-01-03', awarded: 3.8 },
      { id: 4, rule: 'professional_bodies/leadership/ec_member', at: '2025-01-04', awarded: 10 },
      { id: 5, rule: 'professional_bodies/leadership/ec_member', at: '2025-02-04', awarded: 10 },
      { id: 6, rule: 'patents/patent/granted', at: '2025-02-04', status: 'pending' },
    ]);
    expect(rulebook[0].id).toBe('fest_phaseshift');
    expect(rulebook.slice(-3).map((c) => c.id)).toEqual(['sponsorship', 'nss_clubs', 'professional_bodies']);
    expect(rulebook.filter((c) => c.full).map((c) => c.id)).toEqual(['nss_clubs', 'professional_bodies']);

    // 20 - 14 = 6 left, less than every role gives.
    expect(category(rulebook, 'fest_phaseshift')).toMatchObject({ counted: 14, room_left: 6 });
    expect(new Set(Object.values(upTo(category(rulebook, 'fest_phaseshift'))))).toEqual(new Set([6]));
    expect(category(rulebook, 'sponsorship')).toMatchObject({ counted: 3.8, room_left: 16.2 });
    expect(upTo(category(rulebook, 'sponsorship'))).toEqual({ 'sponsorship/per_rupee': 16.2 });
    expect(new Set(Object.values(upTo(category(rulebook, 'nss_clubs'))))).toEqual(new Set([0]));
    // Pending points take no room.
    expect(category(rulebook, 'patents')).toMatchObject({ counted: 0, room_left: 20 });
  });

  it('hides retired items and what is empty without them', () => {
    const rulebook = book(small);
    expect(rulebook.map((c) => c.id)).toEqual(['a', 'b', 'c']);
    expect(upTo(category(rulebook, 'a'))).toEqual({ 'p/one': 5, 'q/one': 8 });
    expect(upTo(category(rulebook, 'c'))).toEqual({ 'units/each': 10 });
  });

  it('respects the activity cap and the group cap', () => {
    // a: 5 + 4 = 9 of 10, activity p 5 of 6, group 9 of 12.
    const rulebook = book(small, [
      { id: 1, rule: 'a/p/one', at: '2025-01-01', awarded: 5 },
      { id: 2, rule: 'a/q/one', at: '2025-01-02', awarded: 4 },
    ]);
    expect(upTo(category(rulebook, 'a'))).toEqual({ 'p/one': 1, 'q/one': 1 });
    expect(category(rulebook, 'b')).toMatchObject({
      counted: 0, cap: 10, room_left: 3, full: false,
      group: { id: 'g', label: 'Group G', cap: 12, counted: 9, room_left: 3 },
    });
    expect(upTo(category(rulebook, 'b'))).toEqual({ 'p/one': 3 });
  });

  it('calls a category full when its group is full', () => {
    // a 10 of 10 and b 2 of 10 fill the group of 12.
    const rulebook = book(small, [
      { id: 1, rule: 'a/q/one', at: '2025-01-01', awarded: 10 },
      { id: 2, rule: 'b/p/one', at: '2025-01-02', awarded: 2 },
    ]);
    expect(rulebook.map((c) => [c.id, c.full])).toEqual([['c', false], ['a', true], ['b', true]]);
    expect(category(rulebook, 'b')).toMatchObject({ counted: 2, cap: 10, room_left: 0 });
  });
});

describe('searchRulebook', () => {
  const rulebook = book(v1);
  const found = (text) => searchRulebook(rulebook, text)
    .flatMap((c) => c.activities.flatMap((a) => a.criteria.map((k) => `${c.id}/${a.id}/${k.id}`)));

  it('finds a category, an activity and a criteria name', () => {
    expect(found('PHASESHIFT')).toHaveLength(5);
    expect(found('book collection')).toEqual(['nss_clubs/book_drive/coordinator', 'nss_clubs/book_drive/coordinator_4plus']);
    expect(found('Filing')).toEqual(['patents/patent/filed']);
    expect(found('certified by faculty')).toEqual([
      'nss_clubs/other_club_activity/certified',
      'teaching_govt_school/teaching/certified',
      'teaching_online_ngo/teaching/certified',
    ]);
  });

  it('ignores case and extra spaces', () => {
    expect(found('  bLoOd \t  DONATION ')).toEqual([
      'nss_clubs/blood_donation/once_semester', 'nss_clubs/blood_donation/more_than_once_year']);
  });

  it('gives everything for an empty text and nothing for an unknown one', () => {
    expect(searchRulebook(rulebook, '   ')).toEqual(rulebook);
    expect(searchRulebook(rulebook, 'zzz')).toEqual([]);
  });

  it('never finds retired items and does not change the rulebook', () => {
    const own = book(small);
    const before = structuredClone(own);
    expect(searchRulebook(own, 'gone')).toEqual([]);
    searchRulebook(own, 'one');
    expect(own).toEqual(before);
  });
});
