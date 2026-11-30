// Pure helper, kept free of Supabase imports so it can be unit tested without env vars.

const MAX_STEM_LENGTH = 100;

function sanitize(part) {
  return part.replace(/[^A-Za-z0-9._-]/g, '_').replace(/_+/g, '_');
}

/**
 * Builds a storage path `<userId>/<uuid>-<safeName>`.
 * Strips path separators and '..', replaces characters outside [A-Za-z0-9._-],
 * and keeps the (lowercased) extension.
 */
export function buildFilePath(userId, fileName) {
  const base = String(fileName ?? '').split(/[\\/]/).pop();
  const cleaned = base.replace(/\.{2,}/g, '.');
  const dot = cleaned.lastIndexOf('.');
  const rawStem = dot > 0 ? cleaned.slice(0, dot) : cleaned;
  const rawExt = dot > 0 ? cleaned.slice(dot + 1) : '';

  const stem = sanitize(rawStem).replace(/^[._]+/, '').slice(0, MAX_STEM_LENGTH) || 'file';
  const ext = sanitize(rawExt).replace(/[._]/g, '').toLowerCase();

  const safeName = ext ? `${stem}.${ext}` : stem;
  return `${userId}/${crypto.randomUUID()}-${safeName}`;
}
