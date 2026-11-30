import { describe, it, expect } from 'vitest';
import { toLocalInputValue, fromLocalInputValue, formatEventDate } from './datetime';

describe('toLocalInputValue', () => {
  it('formats as YYYY-MM-DDTHH:mm', () => {
    expect(toLocalInputValue('2026-03-05T10:07:00.000Z')).toMatch(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/);
  });

  it('matches the local time of the instant', () => {
    const d = new Date(2026, 2, 5, 9, 4); // local 2026-03-05 09:04
    expect(toLocalInputValue(d.toISOString())).toBe('2026-03-05T09:04');
  });

  it('returns null for invalid input', () => {
    expect(toLocalInputValue('not a date')).toBeNull();
    expect(toLocalInputValue('')).toBeNull();
    expect(toLocalInputValue(null)).toBeNull();
    expect(toLocalInputValue(undefined)).toBeNull();
  });
});

describe('fromLocalInputValue', () => {
  it('interprets the value as local time and returns a UTC ISO string', () => {
    const expected = new Date(2026, 2, 5, 9, 4).toISOString();
    expect(fromLocalInputValue('2026-03-05T09:04')).toBe(expected);
  });

  it('returns null for invalid input', () => {
    expect(fromLocalInputValue('garbage')).toBeNull();
    expect(fromLocalInputValue('2026-13-45T99:99')).toBeNull();
    expect(fromLocalInputValue('')).toBeNull();
    expect(fromLocalInputValue('   ')).toBeNull();
    expect(fromLocalInputValue(null)).toBeNull();
    expect(fromLocalInputValue(undefined)).toBeNull();
  });
});

describe('round trip', () => {
  it('keeps the same minute', () => {
    for (const iso of ['2026-03-05T10:07:00.000Z', '2025-12-31T23:59:00.000Z', '2026-06-01T00:00:00.000Z']) {
      const local = toLocalInputValue(iso);
      expect(toLocalInputValue(fromLocalInputValue(local))).toBe(local);
      expect(fromLocalInputValue(local)).toBe(iso);
    }
  });
});

describe('formatEventDate', () => {
  it('contains the year and is not the raw ISO string', () => {
    const iso = new Date(2026, 2, 5, 9, 4).toISOString();
    const out = formatEventDate(iso);
    expect(out).toContain('2026');
    expect(out).not.toBe(iso);
    expect(out).not.toContain('T');
  });

  it('returns "Unknown date" for invalid input', () => {
    expect(formatEventDate('not a date')).toBe('Unknown date');
    expect(formatEventDate('')).toBe('Unknown date');
    expect(formatEventDate(null)).toBe('Unknown date');
    expect(formatEventDate(undefined)).toBe('Unknown date');
  });
});
