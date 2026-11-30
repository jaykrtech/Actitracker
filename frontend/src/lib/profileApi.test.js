import { describe, it, expect, vi } from 'vitest';

vi.mock('./supabaseClient', () => ({ supabase: {} }));
const { validateProfile, getProfile } = await import('./profileApi.js');

describe('validateProfile', () => {
  it('accepts valid profiles', () => {
    expect(validateProfile({ entryType: 'regular', admissionYear: 2022 }, 2026)).toEqual([]);
    expect(validateProfile({ entryType: 'lateral', admissionYear: 2027 }, 2026)).toEqual([]);
    expect(validateProfile({ entryType: 'lateral', admissionYear: 2000 }, 2026)).toEqual([]);
  });
  it('rejects bad entry type', () => {
    expect(validateProfile({ entryType: 'x', admissionYear: 2022 }, 2026)).toHaveLength(1);
    expect(validateProfile({ admissionYear: 2022 }, 2026)).toHaveLength(1);
  });
  it('rejects bad years', () => {
    for (const y of [1999, 2028, 2022.5, NaN, null, '2022']) {
      expect(validateProfile({ entryType: 'regular', admissionYear: y }, 2026), String(y)).toHaveLength(1);
    }
  });
  it('reports both errors', () => {
    expect(validateProfile({}, 2026)).toHaveLength(2);
  });
});

describe('getProfile', () => {
  it('reads metadata', () => {
    expect(getProfile({ user_metadata: { entry_type: 'lateral', admission_year: 2023 } })).toEqual({ entryType: 'lateral', admissionYear: 2023 });
  });
  it('returns nulls when unset', () => {
    expect(getProfile({})).toEqual({ entryType: null, admissionYear: null });
    expect(getProfile(null)).toEqual({ entryType: null, admissionYear: null });
  });
});
