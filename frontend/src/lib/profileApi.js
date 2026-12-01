import { supabase } from './supabaseClient';
import { userMessage } from './errors';

const ENTRY_TYPES = ['regular', 'lateral'];

export function getProfile(user) {
  const meta = user?.user_metadata ?? {};
  const year = Number(meta.admission_year);
  return {
    entryType: ENTRY_TYPES.includes(meta.entry_type) ? meta.entry_type : null,
    admissionYear: Number.isInteger(year) && meta.admission_year != null ? year : null,
  };
}

// Returns an array of readable error messages (empty when valid).
export function validateProfile(profile, currentYear) {
  const errors = [];
  if (!ENTRY_TYPES.includes(profile?.entryType)) {
    errors.push('Choose Regular or Lateral entry.');
  }
  const year = profile?.admissionYear;
  if (!Number.isInteger(year) || year < 2000 || year > currentYear + 1) {
    errors.push(`Year of admission must be a whole year between 2000 and ${currentYear + 1}.`);
  }
  return errors;
}

export async function saveProfile({ entryType, admissionYear }) {
  const errors = validateProfile({ entryType, admissionYear }, new Date().getFullYear());
  if (errors.length > 0) throw new Error(errors.join(' '));
  const { data, error } = await supabase.auth.updateUser({
    data: { entry_type: entryType, admission_year: admissionYear },
  });
  if (error) throw new Error(userMessage(error, `Could not save your profile: ${error.message}`));
  return data.user;
}
