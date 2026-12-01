import { useState, useEffect } from 'react';
import { supabase } from '../lib/supabaseClient';
import { isCollegeEmail } from '../lib/auth';
import { getProfile } from '../lib/profileApi';
import { userMessage } from '../lib/errors';
import ProfilePanel from './ProfilePanel';

const REJECT_MESSAGE = 'Please sign in with your @bmsce.ac.in college account.';

function AuthGate({ children }) {
  const [session, setSession] = useState(null);
  const [checking, setChecking] = useState(true);
  const [notice, setNotice] = useState('');
  const [profileOpen, setProfileOpen] = useState(false);
  const [sessionError, setSessionError] = useState('');
  const [signingIn, setSigningIn] = useState(false);
  const [signInError, setSignInError] = useState('');
  const [signingOut, setSigningOut] = useState(false);
  const [signOutError, setSignOutError] = useState('');

  useEffect(() => {
    const applySession = (next) => {
      if (next && !isCollegeEmail(next.user?.email)) {
        setNotice(REJECT_MESSAGE);
        setSession(null);
        // Deferred: calling auth methods synchronously inside onAuthStateChange can deadlock.
        setTimeout(() => supabase.auth.signOut(), 0);
        return;
      }
      setSession(next);
    };

    supabase.auth.getSession().then(({ data, error }) => {
      if (error) throw error;
      applySession(data.session);
      setChecking(false);
    }).catch((err) => {
      setSessionError(userMessage(err, err?.message || 'Could not check your sign-in status.'));
      setChecking(false);
    });

    const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, next) => {
      applySession(next);
      setChecking(false);
    });

    return () => subscription.unsubscribe();
  }, []);

  const signIn = async () => {
    setNotice('');
    setSignInError('');
    setSigningIn(true);
    try {
      const { error } = await supabase.auth.signInWithOAuth({
        provider: 'google',
        options: {
          redirectTo: window.location.origin,
          queryParams: { hd: 'bmsce.ac.in', prompt: 'select_account' },
        },
      });
      if (error) throw error;
      // On success the browser is redirected to Google, so stay in the pending state.
    } catch (err) {
      setSignInError(
        userMessage(err, err?.message || 'Could not start Google sign-in. Please try again.'),
      );
      setSigningIn(false);
    }
  };

  const signOut = async () => {
    setSignOutError('');
    setSigningOut(true);
    try {
      const { error } = await supabase.auth.signOut();
      if (error) throw error;
    } catch (err) {
      setSignOutError(userMessage(err, err?.message || 'Could not sign out. Please try again.'));
    } finally {
      setSigningOut(false);
    }
  };

  if (checking) {
    return <div className="app-container"><div className="panel empty-state">Loading…</div></div>;
  }

  if (sessionError) {
    return (
      <div className="app-container">
        <div className="panel auth-panel">
          <div className="error-message" role="alert">{sessionError}</div>
          <button className="btn-submit" onClick={() => window.location.reload()}>Try again</button>
        </div>
      </div>
    );
  }

  if (!session) {
    return (
      <div className="app-container">
        <header className="header">
          <h1>Actitracker</h1>
          <p>Your personal certificate and activity point tracker.</p>
        </header>
        <div className="panel auth-panel">
          <p className="auth-about">
            Actitracker helps BMSCE students track their AICTE activity points against the
            college's rules. Upload your certificates, see how many points count in each
            category, and check progress towards your target. Sign in with your @bmsce.ac.in
            Google account. This is a student project, not an official BMSCE service.
          </p>
          {notice && <div className="error-message" role="alert">{notice}</div>}
          {signInError && <div className="error-message" role="alert">{signInError}</div>}
          <button className="btn-submit" onClick={signIn} disabled={signingIn}>
            {signingIn ? 'Redirecting to Google…' : 'Sign in with Google'}
          </button>
          <p className="auth-footer"><a href="/privacy.html">Privacy policy</a></p>
        </div>
      </div>
    );
  }

  const profile = getProfile(session.user);

  const handleProfileSaved = async () => {
    // Refresh so the new metadata reaches the session without a reload.
    const refreshFailed = new Error("Saved, but couldn't refresh. Reload the page to see the new target.");
    let result;
    try {
      result = await supabase.auth.refreshSession();
    } catch {
      throw refreshFailed;
    }
    if (result.error || !result.data.session) throw refreshFailed;
    setSession(result.data.session);
    setProfileOpen(false);
  };

  return (
    <>
      <div className="user-bar">
        <span>{session.user.email}</span>
        <button className="btn-view" onClick={() => setProfileOpen((v) => !v)}>Profile</button>
        <button className="btn-view" onClick={signOut} disabled={signingOut}>
          {signingOut ? 'Signing out…' : 'Sign out'}
        </button>
        {signOutError && <span className="error-message" role="alert">{signOutError}</span>}
      </div>
      {profileOpen && (
        <div className="app-container">
          <ProfilePanel profile={profile} onSaved={handleProfileSaved} onCancel={() => setProfileOpen(false)} />
        </div>
      )}
      {children({ profile, openProfile: () => setProfileOpen(true) })}
    </>
  );
}

export default AuthGate;
