import { supabase } from './supabaseClient';
import { buildFilePath } from './filePath';

export { buildFilePath };

const BUCKET = 'entry-files';
const SIGNED_URL_SECONDS = 600; // 10 minutes
// Placeholder until categories exist (PLAN.md T2.2).
const PLACEHOLDER_ID = 'uncategorized';

export async function listEntries() {
  const { data, error } = await supabase
    .from('entries')
    .select('*')
    .order('event_datetime', { ascending: false });
  if (error) throw new Error(`Could not load entries: ${error.message}`);
  return data;
}

export async function createEntry({ file, eventName, points, eventDatetime }) {
  const { data: userData, error: userError } = await supabase.auth.getUser();
  if (userError || !userData?.user) {
    throw new Error(`Could not verify your sign-in: ${userError?.message ?? 'no user session'}`);
  }

  const filePath = buildFilePath(userData.user.id, file.name);

  const { error: uploadError } = await supabase.storage
    .from(BUCKET)
    .upload(filePath, file, { contentType: file.type, upsert: false });
  if (uploadError) throw new Error(`Could not upload the file: ${uploadError.message}`);

  const { error: insertError } = await supabase.from('entries').insert({
    category_id: PLACEHOLDER_ID,
    activity_id: PLACEHOLDER_ID,
    event_name: eventName,
    points: Number(points),
    event_datetime: new Date(eventDatetime).toISOString(),
    file_path: filePath,
  });

  if (insertError) {
    const { error: cleanupError } = await supabase.storage.from(BUCKET).remove([filePath]);
    const suffix = cleanupError
      ? ` The uploaded file could not be cleaned up either (${cleanupError.message}).`
      : '';
    throw new Error(`Could not save the entry: ${insertError.message}.${suffix}`);
  }
}

export async function deleteEntry(entry) {
  const { error: removeError } = await supabase.storage.from(BUCKET).remove([entry.file_path]);
  if (removeError) {
    throw new Error(`Could not delete the file, entry kept: ${removeError.message}`);
  }

  const { error: deleteError } = await supabase.from('entries').delete().eq('id', entry.id);
  if (deleteError) {
    throw new Error(`The file was deleted but the entry could not be removed: ${deleteError.message}`);
  }
}

export async function getViewUrl(filePath) {
  const { data, error } = await supabase.storage
    .from(BUCKET)
    .createSignedUrl(filePath, SIGNED_URL_SECONDS);
  if (error) throw new Error(`Could not open the file: ${error.message}`);
  return data.signedUrl;
}
