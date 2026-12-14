import { describe, it, expect } from 'vitest';
import { readConfig } from './config.js';

const URL_OK = 'https://abcdefgh.supabase.co';
const KEY_OK = 'test-key-value-123';
const ok = (over = {}) => ({ VITE_SUPABASE_URL: URL_OK, VITE_SUPABASE_ANON_KEY: KEY_OK, ...over });

describe('readConfig', () => {
  it('returns the two values', () => {
    expect(readConfig(ok())).toEqual({ supabaseUrl: URL_OK, supabaseAnonKey: KEY_OK });
  });
  it('trims whitespace', () => {
    expect(readConfig(ok({ VITE_SUPABASE_URL: `  ${URL_OK} ` })).supabaseUrl).toBe(URL_OK);
  });
  it('rejects missing or blank values', () => {
    expect(() => readConfig({})).toThrow(/VITE_SUPABASE_URL/);
    expect(() => readConfig(undefined)).toThrow(/VITE_SUPABASE_URL/);
    expect(() => readConfig(ok({ VITE_SUPABASE_URL: '   ' }))).toThrow(/VITE_SUPABASE_URL/);
    expect(() => readConfig(ok({ VITE_SUPABASE_ANON_KEY: undefined }))).toThrow(/VITE_SUPABASE_ANON_KEY/);
    expect(() => readConfig(ok({ VITE_SUPABASE_ANON_KEY: '' }))).toThrow(/VITE_SUPABASE_ANON_KEY/);
  });
  it('rejects the .env.example placeholders', () => {
    expect(() => readConfig(ok({ VITE_SUPABASE_URL: 'https://your-project-ref.supabase.co' }))).toThrow(/placeholder/);
    expect(() => readConfig(ok({ VITE_SUPABASE_ANON_KEY: 'your-anon-public-key' }))).toThrow(/placeholder/);
  });
  it('rejects invalid URLs', () => {
    expect(() => readConfig(ok({ VITE_SUPABASE_URL: 'not a url' }))).toThrow(/not a valid URL/);
  });
  it('rejects http except for localhost and 127.0.0.1', () => {
    expect(() => readConfig(ok({ VITE_SUPABASE_URL: 'http://abcdefgh.supabase.co' }))).toThrow(/https/);
    expect(() => readConfig(ok({ VITE_SUPABASE_URL: 'ftp://abcdefgh.supabase.co' }))).toThrow(/https/);
    expect(readConfig(ok({ VITE_SUPABASE_URL: 'http://localhost:54321' })).supabaseUrl).toBe('http://localhost:54321');
    expect(readConfig(ok({ VITE_SUPABASE_URL: 'http://127.0.0.1:54321' })).supabaseUrl).toBe('http://127.0.0.1:54321');
  });
  it('never puts values in error messages', () => {
    const cases = [
      ok({ VITE_SUPABASE_URL: 'http://secret-host.example.com' }),
      ok({ VITE_SUPABASE_URL: 'secret url' }),
    ];
    for (const env of cases) {
      expect(() => readConfig(env)).toThrow();
      try {
        readConfig(env);
      } catch (e) {
        expect(e.message).not.toMatch(/secret/);
      }
    }
  });
});
