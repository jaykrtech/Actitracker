import { useState, useEffect } from 'react';
import { supabase } from '../lib/supabaseClient';
import { isCollegeEmail } from '../lib/auth';

const REJECT_MESSAGE = 'Please sign in with your @bmsce.ac.in college account.';

function AuthGate({ children }) {
  const [session, setSession] = useState(null);
  const [checking, setChecking] = useState(true);
  const [notice, setNotice] = useState('');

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

    supabase.auth.getSession().then(({ data }) => {
      applySession(data.session);
      setChecking(false);
    });

    const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, next) => {
      applySession(next);
      setChecking(false);
    });

    return () => subscription.unsubscribe();
  }, []);

  const signIn = () => {
    setNotice('');
    supabase.auth.signInWithOAuth({
      provider: 'google',
      options: {
        redirectTo: window.location.origin,
        queryParams: { hd: 'bmsce.ac.in', prompt: 'select_account' },
      },
    });
  };

  if (checking) {
    return <div className="app-container"><div className="panel empty-state">Loading…</div></div>;
  }

  if (!session) {
    return (
      <div className="app-container">
        <header className="header">
          <h1>Actitracker</h1>
          <p>Your personal certificate and activity point tracker.</p>
        </header>
        <div className="panel auth-panel">
          {notice && <div className="error-message">{notice}</div>}
          <button className="btn-submit" onClick={signIn}>Sign in with Google</button>
        </div>
      </div>
    );
  }

  return (
    <>
      <div className="user-bar">
        <span>{session.user.email}</span>
        <button className="btn-view" onClick={() => supabase.auth.signOut()}>Sign out</button>
      </div>
      {children}
    </>
  );
}

export default AuthGate;
