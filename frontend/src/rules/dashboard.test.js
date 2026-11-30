import { describe, it, expect } from 'vitest';
import { groupByCategory } from './dashboard';

const rules = {
  categories: [
    { id: 'a', label: 'A', cap: 20 },
    { id: 'b', label: 'B', cap: 20 },
    { id: 'c', label: 'C', cap: 10 },
  ],
};
const e = (id, category_id, event_datetime) => ({ id, category_id, event_datetime });
const evaluation = {
  results: {
    1: { status: 'counted' },
    2: { status: 'partial' },
    3: { status: 'invalid' },
    4: { status: 'counted' },
  },
  totals: { byCategory: { a: 15, b: 7, c: 0 } },
};

describe('groupByCategory', () => {
  const entries = [
    e(1, 'a', '2025-01-01T10:00:00Z'),
    e(2, 'a', '2025-03-01T10:00:00Z'),
    e(3, 'a', '2025-02-01T10:00:00Z'),
    e(4, 'b', '2025-02-01T10:00:00Z'),
  ];
  const out = groupByCategory(entries, evaluation, rules);

  it('orders categories by rules and uses engine counted/cap', () => {
    expect(out.categories.map((c) => c.category.id)).toEqual(['a', 'b']);
    expect(out.categories[0]).toMatchObject({ counted: 15, cap: 20 });
    expect(out.categories[1]).toMatchObject({ counted: 7, cap: 20 });
  });

  it('sorts entries by event date descending', () => {
    expect(out.categories[0].entries.map((x) => x.id)).toEqual([2, 1]);
  });

  it('puts invalid entries in a separate list, not in a category', () => {
    expect(out.invalid.map((x) => x.id)).toEqual([3]);
    expect(out.categories[0].entries.some((x) => x.id === 3)).toBe(false);
  });

  it('lists categories without entries', () => {
    expect(out.emptyCategories).toEqual([{ id: 'c', label: 'C', cap: 10 }]);
  });

  it('treats an entry with an unknown category or missing result as invalid', () => {
    const o = groupByCategory([e(9, 'zzz', '2025-01-01'), e(10, 'a', '2025-01-01')], evaluation, rules);
    expect(o.invalid.map((x) => x.id).sort()).toEqual([10, 9]);
  });

  it('handles no entries', () => {
    const o = groupByCategory([], { results: {}, totals: { byCategory: {} } }, rules);
    expect(o.categories).toEqual([]);
    expect(o.invalid).toEqual([]);
    expect(o.emptyCategories).toHaveLength(3);
  });
});
