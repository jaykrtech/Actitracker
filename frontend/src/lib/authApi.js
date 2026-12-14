import { supabase } from './supabaseClient';

// Every function throws the original Supabase error object (not re-wrapped),
// so userMessage() can still recognise network errors.

export async function getSession() {
  const { data, error } = await supabase.auth.getSession();
  if (error) throw error;
  return data.session;
}

// Calls `callback(event, session)` on every auth change. Returns an unsubscribe function.
export function onAuthChange(callback) {
  const { data: { subscription } } = supabase.auth.onAuthStateChange(callback);
  return () => subscription.unsubscribe();
}

export async function signInWithGoogle() {
  const { error } = await supabase.auth.signInWithOAuth({
    provider: 'google',
    options: {
      redirectTo: window.location.origin,
      queryParams: { hd: 'bmsce.ac.in', prompt: 'select_account' },
    },
  });
  if (error) throw error;
}

export async function signOut() {
  const { error } = await supabase.auth.signOut();
  if (error) throw error;
}

// Returns the refreshed session. Throws if the refresh fails or returns no session.
export async function refreshSession() {
  const { data, error } = await supabase.auth.refreshSession();
  if (error) throw error;
  if (!data?.session) throw new Error('No session after refresh.');
  return data.session;
}
