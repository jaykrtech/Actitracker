// Conversions between ISO timestamps (UTC, as stored in the DB) and the
// value format of <input type="datetime-local"> (local time, no zone).

const pad = (n) => String(n).padStart(2, '0');

// ISO string -> "YYYY-MM-DDTHH:mm" in the browser's local time. Invalid input -> null.
export function toLocalInputValue(isoString) {
  if (typeof isoString !== 'string' || isoString.trim() === '') return null;
  const d = new Date(isoString);
  if (Number.isNaN(d.getTime())) return null;
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

// "YYYY-MM-DDTHH:mm" (local time) -> ISO string (UTC). Invalid input -> null.
export function fromLocalInputValue(localString) {
  if (typeof localString !== 'string' || localString.trim() === '') return null;
  const d = new Date(localString);
  if (Number.isNaN(d.getTime())) return null;
  return d.toISOString();
}

const eventDateFormat = new Intl.DateTimeFormat('en-IN', {
  day: 'numeric',
  month: 'short',
  year: 'numeric',
  hour: 'numeric',
  minute: '2-digit',
});

// ISO string -> e.g. "5 Mar 2026, 9:04 am" in the browser's local time. Invalid input -> "Unknown date".
export function formatEventDate(isoString) {
  if (typeof isoString !== 'string' || isoString.trim() === '') return 'Unknown date';
  const d = new Date(isoString);
  if (Number.isNaN(d.getTime())) return 'Unknown date';
  return eventDateFormat.format(d);
}
