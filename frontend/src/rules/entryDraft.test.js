import { describe, it, expect } from 'vitest';
import rules from './rulesData.js';
import { buildDraft, getSelectableOptions, MAX_STORED_POINTS } from './entryDraft.js';

const base = {
  categoryId: '',
  activityId: '',
  criteriaId: '',
  eventName: 'Event',
  points: '',
  units: '',
  eventDatetime: '2026-03-01T10:00',
  supersedesId: '',
};
const form = (over) => ({ ...base, ...over });

const blood = { categoryId: 'nss_clubs', activityId: 'blood_donation', criteriaId: 'once_semester' };
const club = { categoryId: 'nss_clubs', activityId: 'other_club_activity', criteriaId: 'certified' };
const walk = { categoryId: 'health', activityId: 'walkathon', criteriaId: 'per_day' };
const sponsor = { categoryId: 'sponsorship', activityId: 'sponsorship', criteriaId: 'per_rupee' };
const journal = { categoryId: 'publications', activityId: 'publication', criteriaId: 'wos_scopus_journal_submitted' };

describe('buildDraft: fixed', () => {
  it('uses the criteria points and ignores user input', () => {
    const d = buildDraft(form({ ...blood, points: '3', units: '9' }), rules);
    expect(d.errors).toEqual([]);
    expect(d.fields.points).toBe(10);
    expect(d.fields.units).toBeNull();
    expect(d.previewPoints).toBe(10);
  });

  it('returns exactly the insert fields', () => {
    const d = buildDraft(form(blood), rules);
    expect(Object.keys(d.fields).sort()).toEqual(
      [
        'activity_id',
        'category_id',
        'criteria_id',
        'event_datetime',
        'event_name',
        'points',
        'supersedes_id',
        'units',
      ].sort(),
    );
    expect(d.fields).toMatchObject({
      category_id: 'nss_clubs',
      activity_id: 'blood_donation',
      criteria_id: 'once_semester',
      event_name: 'Event',
      event_datetime: '2026-03-01T10:00',
      supersedes_id: null,
    });
  });

  it('trims the event name', () => {
    expect(buildDraft(form({ ...blood, eventName: '  Camp  ' }), rules).fields.event_name).toBe('Camp');
  });
});

describe('buildDraft: assessed', () => {
  it('accepts a valid value, including one decimal', () => {
    const d = buildDraft(form({ ...club, points: '7.5' }), rules);
    expect(d.errors).toEqual([]);
    expect(d.fields.points).toBe(7.5);
    expect(d.fields.units).toBeNull();
  });

  it('accepts the bounds 0 and max', () => {
    expect(buildDraft(form({ ...club, points: '0' }), rules).errors).toEqual([]);
    expect(buildDraft(form({ ...club, points: '20' }), rules).errors).toEqual([]);
  });

  it.each(['-0.1', '20.1', '0.05', '', 'abc'])('rejects %j', (points) => {
    const d = buildDraft(form({ ...club, points }), rules);
    expect(d.errors.length).toBeGreaterThan(0);
    expect(d.previewPoints).toBeNull();
  });

  it('uses the activity max (dept seminar organiser max 5)', () => {
    const org = { categoryId: 'dept_seminar_organizing', activityId: 'organizer', criteriaId: 'certified' };
    expect(buildDraft(form({ ...org, points: '5' }), rules).errors).toEqual([]);
    expect(buildDraft(form({ ...org, points: '5.1' }), rules).errors.length).toBe(1);
  });
});

describe('buildDraft: perUnit', () => {
  it('stores min(raw, 20) and the units; preview is the raw value', () => {
    const d = buildDraft(form({ ...walk, units: '12' }), rules);
    expect(d.errors).toEqual([]);
    expect(d.previewPoints).toBe(24);
    expect(d.fields.points).toBe(MAX_STORED_POINTS);
    expect(d.fields.units).toBe(12);
  });

  it('stores raw when under 20', () => {
    const d = buildDraft(form({ ...walk, units: '5' }), rules);
    expect(d.fields.points).toBe(10);
    expect(d.previewPoints).toBe(10);
  });

  it('works out sponsorship rounding via the engine (38,000 -> 3.8)', () => {
    const d = buildDraft(form({ ...sponsor, units: '38000' }), rules);
    expect(d.errors).toEqual([]);
    expect(d.fields.points).toBe(3.8);
    expect(d.fields.units).toBe(38000);
  });

  it.each(['0', '1.5', '-2', '', 'abc'])('rejects units %j', (units) => {
    const d = buildDraft(form({ ...walk, units }), rules);
    expect(d.errors.length).toBeGreaterThan(0);
    expect(d.previewPoints).toBeNull();
  });
});

describe('buildDraft: stages and supersedes', () => {
  it('keeps supersedes_id for a staged activity', () => {
    const d = buildDraft(form({ ...journal, supersedesId: 'abc' }), rules);
    expect(d.fields.supersedes_id).toBe('abc');
  });

  it('drops a stale supersedes_id for a non-staged activity', () => {
    const d = buildDraft(form({ ...blood, supersedesId: 'abc' }), rules);
    expect(d.fields.supersedes_id).toBeNull();
  });

  it('blank supersedes is null', () => {
    expect(buildDraft(form(journal), rules).fields.supersedes_id).toBeNull();
  });
});

describe('buildDraft: required fields and selection', () => {
  it('requires a category, activity and criteria in order', () => {
    expect(buildDraft(form({}), rules).errors).toContain('Select a category');
    expect(buildDraft(form({ categoryId: 'nss_clubs' }), rules).errors).toContain('Select an activity');
    expect(
      buildDraft(form({ categoryId: 'nss_clubs', activityId: 'blood_donation' }), rules).errors,
    ).toContain('Select a role or criteria');
  });

  it('requires event name and datetime', () => {
    const d = buildDraft(form({ ...blood, eventName: '   ', eventDatetime: '' }), rules);
    expect(d.errors).toContain('Event name is required');
    expect(d.errors).toContain('Date and time of the event are required');
  });

  it('rejects an unknown id', () => {
    const d = buildDraft(form({ categoryId: 'nope', activityId: 'x', criteriaId: 'y' }), rules);
    expect(d.errors).toContain('Unknown category "nope"');
  });
});

describe('retired items', () => {
  const retiredRules = {
    ...rules,
    categories: [
      {
        id: 'cat',
        label: 'Cat',
        cap: 20,
        group: null,
        activities: [
          {
            id: 'act',
            label: 'Act',
            cap: 20,
            stages: false,
            criteria: [
              { id: 'old', label: 'Old', type: 'fixed', points: 5, retired: true },
              { id: 'new', label: 'New', type: 'fixed', points: 5 },
            ],
          },
          { id: 'oldact', label: 'Old act', cap: 20, stages: false, retired: true, criteria: [{ id: 'k', label: 'K', type: 'fixed', points: 5 }] },
        ],
      },
      { id: 'oldcat', label: 'Old cat', cap: 20, group: null, retired: true, activities: [{ id: 'a', label: 'A', cap: 20, criteria: [{ id: 'k', label: 'K', type: 'fixed', points: 5 }] }] },
    ],
  };

  it('are not offered', () => {
    expect(getSelectableOptions(retiredRules, {}).categories.map((c) => c.id)).toEqual(['cat']);
    const o = getSelectableOptions(retiredRules, { categoryId: 'cat', activityId: 'act' });
    expect(o.activities.map((a) => a.id)).toEqual(['act']);
    expect(o.criteria.map((k) => k.id)).toEqual(['new']);
  });

  it('give no children under a retired parent', () => {
    expect(getSelectableOptions(retiredRules, { categoryId: 'oldcat' }).activities).toEqual([]);
    expect(getSelectableOptions(retiredRules, { categoryId: 'cat', activityId: 'oldact' }).criteria).toEqual([]);
  });

  it('are rejected for new entries', () => {
    const f = form({ categoryId: 'cat', activityId: 'act', criteriaId: 'old' });
    expect(buildDraft(f, retiredRules).errors.length).toBe(1);
    expect(buildDraft(form({ categoryId: 'oldcat', activityId: 'a', criteriaId: 'k' }), retiredRules).errors.length).toBe(1);
  });
});

describe('getSelectableOptions', () => {
  it('lists all categories and nothing below with no selection', () => {
    const o = getSelectableOptions(rules);
    expect(o.categories.length).toBe(rules.categories.length);
    expect(o.activities).toEqual([]);
    expect(o.criteria).toEqual([]);
  });

  it('lists children of the selection', () => {
    const o = getSelectableOptions(rules, { categoryId: 'nss_clubs', activityId: 'blood_donation' });
    expect(o.activities.map((a) => a.id)).toContain('indec');
    expect(o.criteria.map((k) => k.id)).toEqual(['once_semester', 'more_than_once_year']);
  });

  it('does not mix activity ids across categories (teaching exists in two)', () => {
    const a = getSelectableOptions(rules, { categoryId: 'teaching_govt_school', activityId: 'teaching' });
    const b = getSelectableOptions(rules, { categoryId: 'teaching_online_ngo', activityId: 'teaching' });
    expect(a.criteria.map((k) => k.id)).toEqual(['certified']);
    expect(b.criteria.map((k) => k.id)).toEqual(['certified']);
  });
});
