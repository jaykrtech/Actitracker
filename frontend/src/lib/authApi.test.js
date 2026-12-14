import { describe, it, expect, vi, beforeEach } from 'vitest';
import { isNetworkError, userMessage, NETWORK_ERROR_MESSAGE } from './errors.js';

const auth = vi.hoisted(() => ({
  getSession: vi.fn(),
  onAuthStateChange: vi.fn(),
  signInWithOAuth: vi.fn(),
  signOut: vi.fn(),
  refreshSession: vi.fn(),
}));
vi.mock('./supabaseClient', () => ({ supabase: { auth } }));
const api = await import('./authApi.js');

beforeEach(() => {
  vi.resetAllMocks();
  vi.stubGlobal('window', { location: { origin: 'https://app.example.com' } });
});

describe('getSession', () => {
  it('returns the session', async () => {
    auth.getSession.mockResolvedValue({ data: { session: { id: 1 } }, error: null });
    expect(await api.getSession()).toEqual({ id: 1 });
  });
  it('returns null when signed out', async () => {
    auth.getSession.mockResolvedValue({ data: { session: null }, error: null });
    expect(await api.getSession()).toBeNull();
  });
  it('throws the original error object', async () => {
    const err = new Error('boom');
    auth.getSession.mockResolvedValue({ data: { session: null }, error: err });
    await expect(api.getSession()).rejects.toBe(err);
  });
});

describe('onAuthChange', () => {
  it('passes the callback and returns an unsubscribe function', () => {
    const unsubscribe = vi.fn();
    auth.onAuthStateChange.mockReturnValue({ data: { subscription: { unsubscribe } } });
    const cb = vi.fn();
    const off = api.onAuthChange(cb);
    expect(auth.onAuthStateChange).toHaveBeenCalledWith(cb);
    expect(unsubscribe).not.toHaveBeenCalled();
    off();
    expect(unsubscribe).toHaveBeenCalledTimes(1);
  });
});

describe('signInWithGoogle', () => {
  it('sends redirectTo, hd and prompt', async () => {
    auth.signInWithOAuth.mockResolvedValue({ error: null });
    await api.signInWithGoogle();
    expect(auth.signInWithOAuth).toHaveBeenCalledWith({
      provider: 'google',
      options: {
        redirectTo: 'https://app.example.com',
        queryParams: { hd: 'bmsce.ac.in', prompt: 'select_account' },
      },
    });
  });
  it('throws the original error object', async () => {
    const err = new Error('nope');
    auth.signInWithOAuth.mockResolvedValue({ error: err });
    await expect(api.signInWithGoogle()).rejects.toBe(err);
  });
});

describe('signOut', () => {
  it('resolves on success', async () => {
    auth.signOut.mockResolvedValue({ error: null });
    await expect(api.signOut()).resolves.toBeUndefined();
  });
  it('throws the original error object', async () => {
    const err = new Error('nope');
    auth.signOut.mockResolvedValue({ error: err });
    await expect(api.signOut()).rejects.toBe(err);
  });
});

describe('refreshSession', () => {
  it('returns the new session', async () => {
    auth.refreshSession.mockResolvedValue({ data: { session: { id: 2 } }, error: null });
    expect(await api.refreshSession()).toEqual({ id: 2 });
  });
  it('throws the original error object', async () => {
    const err = new Error('nope');
    auth.refreshSession.mockResolvedValue({ data: { session: null }, error: err });
    await expect(api.refreshSession()).rejects.toBe(err);
  });
  it('throws when no session comes back', async () => {
    auth.refreshSession.mockResolvedValue({ data: { session: null }, error: null });
    await expect(api.refreshSession()).rejects.toThrow();
  });
});

describe('network errors stay recognisable', () => {
  it('userMessage still maps the thrown error to the friendly message', async () => {
    const err = Object.assign(new Error('Failed to fetch'), { name: 'AuthRetryableFetchError' });
    auth.signOut.mockResolvedValue({ error: err });
    const thrown = await api.signOut().catch((e) => e);
    expect(thrown).toBe(err);
    expect(isNetworkError(thrown)).toBe(true);
    expect(userMessage(thrown, 'fallback')).toBe(NETWORK_ERROR_MESSAGE);
  });
});
