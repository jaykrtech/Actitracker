import { describe, it, expect } from 'vitest';
import { NETWORK_ERROR_MESSAGE, isNetworkError, userMessage } from './errors';

describe('isNetworkError', () => {
  it('detects the browser fetch TypeError', () => {
    expect(isNetworkError(new TypeError('Failed to fetch'))).toBe(true);
  });

  it('detects a Supabase error object wrapping the fetch failure', () => {
    expect(isNetworkError({ message: 'TypeError: Failed to fetch', details: '' })).toBe(true);
  });

  it('detects an error named AuthRetryableFetchError', () => {
    expect(isNetworkError({ name: 'AuthRetryableFetchError', message: 'boom', status: 0 })).toBe(true);
  });

  it('detects Firefox-style messages', () => {
    expect(isNetworkError(new TypeError('NetworkError when attempting to fetch resource.'))).toBe(true);
  });

  it('detects Safari-style messages', () => {
    expect(isNetworkError(new TypeError('Load failed'))).toBe(true);
  });

  it('does not flag a Supabase database error', () => {
    expect(isNetworkError({ message: 'new row violates row-level security policy', code: '42501' })).toBe(false);
  });

  it('does not flag a plain Error', () => {
    expect(isNetworkError(new Error('boom'))).toBe(false);
  });

  it('is false for unknown values', () => {
    expect(isNetworkError(null)).toBe(false);
    expect(isNetworkError(undefined)).toBe(false);
    expect(isNetworkError(42)).toBe(false);
    expect(isNetworkError({})).toBe(false);
  });
});

describe('userMessage', () => {
  it('returns the friendly message for a network TypeError', () => {
    expect(userMessage(new TypeError('Failed to fetch'), 'Could not load entries: Failed to fetch'))
      .toBe(NETWORK_ERROR_MESSAGE);
  });

  it('returns the friendly message for AuthRetryableFetchError', () => {
    expect(userMessage({ name: 'AuthRetryableFetchError', message: 'x' }, 'fallback')).toBe(NETWORK_ERROR_MESSAGE);
  });

  it('returns the friendly message for Firefox and Safari wording', () => {
    expect(userMessage(new TypeError('NetworkError when attempting to fetch resource.'), 'f')).toBe(NETWORK_ERROR_MESSAGE);
    expect(userMessage(new TypeError('Load failed'), 'f')).toBe(NETWORK_ERROR_MESSAGE);
  });

  it('keeps the fallback for a Supabase error object that is not a network error', () => {
    const err = { message: 'duplicate key value', code: '23505' };
    expect(userMessage(err, 'Could not save the entry: duplicate key value')).toBe(
      'Could not save the entry: duplicate key value',
    );
  });

  it('keeps the fallback for a plain Error', () => {
    expect(userMessage(new Error('boom'), 'Could not do it: boom')).toBe('Could not do it: boom');
  });

  it('uses the error message when no fallback is given', () => {
    expect(userMessage(new Error('boom'))).toBe('boom');
    expect(userMessage({ message: 'db says no' })).toBe('db says no');
  });

  it('handles unknown values', () => {
    expect(userMessage(undefined, 'fallback')).toBe('fallback');
    expect(userMessage(null)).toBe('');
    expect(userMessage(42)).toBe('');
  });
});
