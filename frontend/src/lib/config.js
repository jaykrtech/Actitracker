// Validates the environment settings the app needs. Pure: pass in an env object.
// Error messages name the variable but never include its value.

const PLACEHOLDERS = {
  VITE_SUPABASE_URL: 'https://your-project-ref.supabase.co',
  VITE_SUPABASE_ANON_KEY: 'your-anon-public-key',
};

const LOCAL_HOSTS = ['localhost', '127.0.0.1'];

function readValue(env, name) {
  const raw = env?.[name];
  const value = typeof raw === 'string' ? raw.trim() : '';
  if (!value) {
    throw new Error(`Missing environment variable: ${name} (see frontend/.env.example)`);
  }
  if (value === PLACEHOLDERS[name]) {
    throw new Error(`Environment variable ${name} still has the .env.example placeholder. Set a real value.`);
  }
  return value;
}

function checkUrl(value) {
  let url;
  try {
    url = new URL(value);
  } catch {
    throw new Error('Environment variable VITE_SUPABASE_URL is not a valid URL.');
  }
  const allowed =
    url.protocol === 'https:' ||
    (url.protocol === 'http:' && LOCAL_HOSTS.includes(url.hostname));
  if (!allowed) {
    throw new Error(
      'Environment variable VITE_SUPABASE_URL must start with https:// (http:// is allowed only for localhost and 127.0.0.1).',
    );
  }
}

export function readConfig(env) {
  const supabaseUrl = readValue(env, 'VITE_SUPABASE_URL');
  checkUrl(supabaseUrl);
  const supabaseAnonKey = readValue(env, 'VITE_SUPABASE_ANON_KEY');
  return { supabaseUrl, supabaseAnonKey };
}
