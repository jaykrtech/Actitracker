export const NETWORK_ERROR_MESSAGE =
  "Couldn't reach the server. Check your internet connection and try again.";

// Chrome/Edge: "Failed to fetch", Firefox: "NetworkError when attempting to fetch resource.",
// Safari: "Load failed", React Native / some polyfills: "Network request failed".
const NETWORK_PATTERN = /failed to fetch|networkerror|load failed|network request failed/i;

function messageOf(err) {
  if (typeof err === 'string') return err;
  if (err && typeof err.message === 'string') return err.message;
  return '';
}

// True when `err` (an Error, a Supabase error object, or a string) is a network/fetch failure.
export function isNetworkError(err) {
  if (!err) return false;
  if (err.name === 'AuthRetryableFetchError') return true;
  return NETWORK_PATTERN.test(messageOf(err));
}

// Network failures become the friendly message; anything else keeps `fallback`
// (the caller's existing message), or the error's own message when no fallback is given.
export function userMessage(err, fallback) {
  if (isNetworkError(err)) return NETWORK_ERROR_MESSAGE;
  return fallback !== undefined ? fallback : messageOf(err);
}
