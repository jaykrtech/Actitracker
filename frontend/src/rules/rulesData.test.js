import { describe, it, expect } from 'vitest';
import rules, { GROUP_CAPS, TARGETS, YEARLY_MINIMUM, ACADEMIC_YEAR_START_MONTH } from './rulesData.js';

const unique = (ids) => new Set(ids).size === ids.length;
const activities = rules.categories.flatMap((c) => c.activities.map((a) => ({ c, a })));
const allCriteria = activities.flatMap(({ c, a }) => a.criteria.map((k) => ({ c, a, k })));

describe('rulesData sanity', () => {
  it('category IDs are unique', () => {
    expect(unique(rules.categories.map((c) => c.id))).toBe(true);
  });

  it('activity IDs are unique within their category', () => {
    for (const c of rules.categories) {
      expect(unique(c.activities.map((a) => a.id)), c.id).toBe(true);
    }
  });

  it('criteria IDs are unique within their activity', () => {
    for (const { c, a } of activities) {
      expect(unique(a.criteria.map((k) => k.id)), `${c.id}/${a.id}`).toBe(true);
    }
  });

  it('every fixed criteria has points <= its activity cap', () => {
    for (const { a, k } of allCriteria.filter(({ k }) => k.type === 'fixed')) {
      expect(typeof k.points).toBe('number');
      expect(k.points, `${a.id}/${k.id}`).toBeLessThanOrEqual(a.cap);
    }
  });

  it('every perUnit criteria has pointsPerUnit, step, unit and minUnits', () => {
    const perUnit = allCriteria.filter(({ k }) => k.type === 'perUnit');
    expect(perUnit.length).toBeGreaterThan(0);
    for (const { k } of perUnit) {
      expect(k.pointsPerUnit).toBeGreaterThan(0);
      expect(k.step).toBeGreaterThan(0);
      expect(typeof k.unit).toBe('string');
      expect(k.minUnits).toBeGreaterThanOrEqual(1);
    }
  });

  it('every assessed criteria has max, and max <= its activity cap', () => {
    const assessed = allCriteria.filter(({ k }) => k.type === 'assessed');
    expect(assessed.length).toBeGreaterThan(0);
    for (const { a, k } of assessed) {
      expect(k.max).toBeGreaterThan(0);
      expect(k.max).toBeLessThanOrEqual(a.cap);
    }
  });

  it('every criteria has a known type', () => {
    for (const { k } of allCriteria) {
      expect(['fixed', 'perUnit', 'assessed']).toContain(k.type);
    }
  });

  it('activities with stages are exactly publication, patent and exam', () => {
    const staged = activities.filter(({ a }) => a.stages).map(({ a }) => a.id).sort();
    expect(staged).toEqual(['exam', 'patent', 'publication']);
  });

  it('every category has group: null until the Dean answers', () => {
    for (const c of rules.categories) expect(c.group).toBeNull();
  });

  it('every category.group is null or a key of rules.groups', () => {
    for (const c of rules.categories) {
      if (c.group !== null) expect(Object.keys(rules.groups), c.id).toContain(c.group);
    }
  });

  it('PHASESHIFT and UTSAV have identical criteria IDs and points', () => {
    const roles = (id) => rules.categories.find((c) => c.id === id).activities[0].criteria.map(({ id, points }) => [id, points]);
    expect(roles('fest_utsav')).toEqual(roles('fest_phaseshift'));
  });

  it('category caps are positive and activity caps do not exceed the category cap', () => {
    for (const { c, a } of activities) {
      expect(c.cap).toBeGreaterThan(0);
      expect(a.cap).toBeLessThanOrEqual(c.cap);
    }
  });

  it('does not include the section 5 items (DPC, project winner)', () => {
    expect(rules.categories.find((c) => c.id.includes('placement'))).toBeUndefined();
    const project = rules.categories.find((c) => c.id === 'project_beyond_curriculum');
    expect(project.activities[0].criteria.map((k) => k.id)).toEqual(['project', 'national_competition']);
  });

  it('exports the global settings', () => {
    expect(TARGETS).toEqual({ regular: 100, lateral: 75 });
    expect(GROUP_CAPS).toEqual({ college: 60, ngo: 40 });
    expect(YEARLY_MINIMUM).toBe(30);
    expect(rules.groups.college.cap).toBe(60);
    expect(rules.groups.ngo.cap).toBe(40);
  });
});

describe('academic year config', () => {
  it('start month is an integer 1-12 and exposed on rules', () => {
    expect(Number.isInteger(ACADEMIC_YEAR_START_MONTH)).toBe(true);
    expect(ACADEMIC_YEAR_START_MONTH).toBeGreaterThanOrEqual(1);
    expect(ACADEMIC_YEAR_START_MONTH).toBeLessThanOrEqual(12);
    expect(rules.academicYearStartMonth).toBe(ACADEMIC_YEAR_START_MONTH);
  });
});
