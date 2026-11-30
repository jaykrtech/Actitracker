import { describe, it, expect } from 'vitest';
import { pointsByAcademicYear, academicYearOf } from './yearly.js';

const opts = { admissionYear: 2022, entryType: 'regular', startMonth: 10, minimum: 30, today: new Date(2024, 5, 15) };
const entry = (id, y, m, d) => ({ id, event_datetime: new Date(y, m, d, 12).toISOString() });
const evalOf = (map) => ({ results: Object.fromEntries(Object.entries(map).map(([k, v]) => [k, { counted: v }])) });

describe('academicYearOf', () => {
  it('month boundary', () => {
    expect(academicYearOf(new Date(2023, 9, 1), 10)).toBe(2023); // Oct
    expect(academicYearOf(new Date(2023, 8, 30), 10)).toBe(2022); // Sep
    expect(academicYearOf(new Date(2024, 0, 5), 10)).toBe(2023);
  });
});

describe('pointsByAcademicYear', () => {
  it('sums counted per year with labels and boundary', () => {
    const entries = [entry('a', 2023, 9, 1), entry('b', 2023, 8, 30)];
    const { years } = pointsByAcademicYear(entries, evalOf({ a: 10, b: 5 }), opts);
    expect(years.map((y) => y.label)).toEqual(['2022–23', '2023–24']);
    expect(years[0].counted).toBe(5);
    expect(years[1].counted).toBe(10);
  });

  it('cuts off at the current academic year and flags it in progress', () => {
    const { years } = pointsByAcademicYear([], evalOf({}), opts);
    expect(years.map((y) => y.startYear)).toEqual([2022, 2023]);
    expect(years.map((y) => y.inProgress)).toEqual([false, true]);
    expect(years.every((y) => !y.meetsMinimum)).toBe(true);
  });

  it('regular covers 4 years, lateral 3', () => {
    const today = new Date(2030, 0, 1);
    expect(pointsByAcademicYear([], evalOf({}), { ...opts, today }).years).toHaveLength(4);
    expect(pointsByAcademicYear([], evalOf({}), { ...opts, today, entryType: 'lateral' }).years).toHaveLength(3);
  });

  it('meetsMinimum at exactly the minimum', () => {
    const { years } = pointsByAcademicYear([entry('a', 2022, 11, 1)], evalOf({ a: 30 }), opts);
    expect(years[0].meetsMinimum).toBe(true);
  });

  it('excess, superseded and invalid entries add 0', () => {
    const entries = [entry('a', 2022, 11, 1), entry('b', 2022, 11, 2), entry('c', 2022, 11, 3), entry('d', 2022, 11, 4)];
    const evaluation = { results: { a: { counted: 8 }, b: { counted: 0, excess: 5 }, c: { counted: 0, status: 'superseded' }, d: { counted: 0, status: 'invalid' } } };
    expect(pointsByAcademicYear(entries, evaluation, opts).years[0].counted).toBe(8);
  });

  it('counts entries outside the covered years', () => {
    const entries = [entry('a', 2020, 11, 1), entry('b', 2024, 11, 1), entry('c', 2023, 11, 1)];
    const r = pointsByAcademicYear(entries, evalOf({ a: 5, b: 5, c: 5 }), opts);
    expect(r.outsideCount).toBe(2); // 2020-21 before admission, 2024-25 after today
    expect(r.years[1].counted).toBe(5);
  });
});
