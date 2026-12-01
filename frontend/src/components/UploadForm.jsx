import { useState, useRef, useMemo } from 'react';
import { Upload, FileText, AlertTriangle, Info } from 'lucide-react';
import imageCompression from 'browser-image-compression';
import { createEntry } from '../lib/entriesApi';
import rules from '../rules/rulesData';
import { findCriteria, evaluateEntries } from '../rules/engine';
import { buildDraft, getSelectableOptions } from '../rules/entryDraft';

const ALLOWED_TYPES = ['application/pdf', 'image/jpeg', 'image/png'];
const MAX_FILE_BYTES = 2 * 1024 * 1024; // 2 MB, matches the bucket limit
const DRAFT_ID = '__draft__';
const WARN_STATUSES = ['partial', 'excess', 'superseded'];

const EMPTY = {
  categoryId: '',
  activityId: '',
  criteriaId: '',
  eventName: '',
  points: '',
  units: '',
  eventDatetime: '',
  supersedesId: '',
};

export default function UploadForm({ entries, onUploadSuccess }) {
  const [form, setForm] = useState(EMPTY);
  const [file, setFile] = useState(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  // Set when the new entry would not be fully counted: { draft, result, uploadable }
  const [pending, setPending] = useState(null);
  const fileInputRef = useRef(null);

  const setField = (patch) => {
    setError('');
    setForm((prev) => ({ ...prev, ...patch }));
  };

  // Changing a parent resets everything below it.
  const onCategory = (categoryId) =>
    setField({ categoryId, activityId: '', criteriaId: '', points: '', units: '', supersedesId: '' });
  const onActivity = (activityId) =>
    setField({ activityId, criteriaId: '', points: '', units: '', supersedesId: '' });
  const onCriteria = (criteriaId) => setField({ criteriaId, points: '', units: '' });

  const options = useMemo(
    () => getSelectableOptions(rules, { categoryId: form.categoryId, activityId: form.activityId }),
    [form.categoryId, form.activityId],
  );
  const draft = useMemo(() => buildDraft(form, rules), [form]);
  const { activity, criteria } = useMemo(
    () => findCriteria(rules, form.categoryId, form.activityId, form.criteriaId),
    [form.categoryId, form.activityId, form.criteriaId],
  );

  const supersedable = useMemo(
    () =>
      activity?.stages
        ? entries.filter((e) => e.category_id === form.categoryId && e.activity_id === form.activityId)
        : [],
    [activity, entries, form.categoryId, form.activityId],
  );
  const supersedesTarget = supersedable.find((e) => e.id === form.supersedesId) || null;

  const handleFileChange = (e) => {
    if (e.target.files[0]) {
      setFile(e.target.files[0]);
      setError('');
    }
  };

  const reset = () => {
    setForm(EMPTY);
    setFile(null);
    setPending(null);
    if (fileInputRef.current) fileInputRef.current.value = '';
  };

  const save = async (fields, uploadable) => {
    setLoading(true);
    setError('');
    try {
      await createEntry({ file: uploadable, fields });
      reset();
      onUploadSuccess();
    } catch (err) {
      setError(err.message || 'Failed to upload certificate. Please try again.');
    } finally {
      setLoading(false);
    }
  };

  const handleSubmit = async (e) => {
    e.preventDefault();
    setError('');

    if (draft.errors.length > 0) {
      setError(draft.errors.join('. ') + '.');
      return;
    }
    if (!file) {
      setError('Please select a certificate file.');
      return;
    }
    if (!ALLOWED_TYPES.includes(file.type)) {
      setError('Only PDF, JPG or PNG files are allowed.');
      return;
    }

    setLoading(true);
    let uploadable;
    try {
      let fileToUpload = file;
      if (file.type === 'image/png' || file.type === 'image/jpeg') {
        try {
          fileToUpload = await imageCompression(file, {
            maxSizeMB: 0.15, // Max 150KB
            maxWidthOrHeight: 1920,
            useWebWorker: false,
            useExif: true,
            fileType: file.type,
          });
        } catch {
          // Compression is best effort; the size check below still applies to the original.
          fileToUpload = file;
        }
      }

      if (fileToUpload.size > MAX_FILE_BYTES) {
        const mb = (fileToUpload.size / (1024 * 1024)).toFixed(1);
        setError(`The file is ${mb} MB after compression. The limit is 2 MB.`);
        return;
      }

      // Keep the original name so the storage path and extension stay meaningful.
      uploadable = new File([fileToUpload], file.name, { type: file.type });
    } finally {
      setLoading(false);
    }

    // Cap check before anything is uploaded (RULES.md "Cap notification before saving").
    const { results } = evaluateEntries(
      [...entries, { ...draft.fields, id: DRAFT_ID, created_at: new Date().toISOString() }],
      rules,
    );
    const result = results[DRAFT_ID];

    if (!result || result.status === 'invalid') {
      setError((result?.reasons ?? ['This entry is not valid.']).join('. '));
      return;
    }
    if (WARN_STATUSES.includes(result.status)) {
      setPending({ fields: draft.fields, result, uploadable });
      return;
    }
    await save(draft.fields, uploadable);
  };

  const locked = loading || pending !== null;

  return (
    <div className="panel">
      <h2 className="panel-title">
        <Upload size={24} aria-hidden="true" /> Add New Certificate
      </h2>

      <form onSubmit={handleSubmit}>
        <fieldset disabled={locked} style={{ border: 'none', padding: 0, margin: 0, minWidth: 0 }}>
          <div className="form-group">
            <label className="form-label" htmlFor="category">Category</label>
            <select
              id="category"
              className="form-input"
              value={form.categoryId}
              onChange={(e) => onCategory(e.target.value)}
            >
              <option value="">Select a category</option>
              {options.categories.map((c) => (
                <option key={c.id} value={c.id}>{c.label}</option>
              ))}
            </select>
          </div>

          <div className="form-group">
            <label className="form-label" htmlFor="activity">Activity</label>
            <select
              id="activity"
              className="form-input"
              value={form.activityId}
              onChange={(e) => onActivity(e.target.value)}
              disabled={!form.categoryId}
            >
              <option value="">Select an activity</option>
              {options.activities.map((a) => (
                <option key={a.id} value={a.id}>{a.label}</option>
              ))}
            </select>
          </div>

          <div className="form-group">
            <label className="form-label" htmlFor="criteria">Role / criteria</label>
            <select
              id="criteria"
              className="form-input"
              value={form.criteriaId}
              onChange={(e) => onCriteria(e.target.value)}
              disabled={!form.activityId}
            >
              <option value="">Select a role or criteria</option>
              {options.criteria.map((k) => (
                <option key={k.id} value={k.id}>{k.label}</option>
              ))}
            </select>
          </div>

          {criteria?.type === 'fixed' && (
            <div className="form-group">
              <span className="form-label">Activity Points</span>
              <p className="points-readonly">{criteria.points} points</p>
            </div>
          )}

          {criteria?.type === 'assessed' && (
            <div className="form-group">
              <label className="form-label" htmlFor="points">Activity Points</label>
              <input
                id="points"
                type="number"
                className="form-input"
                min="0"
                max={criteria.max}
                step="0.1"
                value={form.points}
                onChange={(e) => setField({ points: e.target.value })}
              />
              <p className="form-hint">
                Enter the points printed on your certificate (max {criteria.max})
              </p>
            </div>
          )}

          {criteria?.type === 'perUnit' && (
            <div className="form-group">
              <label className="form-label" htmlFor="units">Number of {criteria.unit}</label>
              <input
                id="units"
                type="number"
                className="form-input"
                min={criteria.minUnits ?? 1}
                step="1"
                value={form.units}
                onChange={(e) => setField({ units: e.target.value })}
              />
              {draft.previewPoints !== null && (
                <p className="form-hint">
                  {form.units} {criteria.unit} → {draft.previewPoints} points (activity max {activity.cap})
                </p>
              )}
            </div>
          )}

          {activity?.stages && (
            <div className="form-group">
              <label className="form-label" htmlFor="supersedes">This upgrades an earlier entry</label>
              <select
                id="supersedes"
                className="form-input"
                value={form.supersedesId}
                onChange={(e) => setField({ supersedesId: e.target.value })}
              >
                <option value="">None</option>
                {supersedable.map((s) => (
                  <option key={s.id} value={s.id}>{s.event_name} ({Number(s.points)} pts)</option>
                ))}
              </select>
              {supersedesTarget && (
                <p className="form-hint info-line">
                  <Info size={14} aria-hidden="true" /> The earlier entry "{supersedesTarget.event_name}" ({Number(supersedesTarget.points)} pts)
                  will stop counting; only the higher stage counts.
                </p>
              )}
            </div>
          )}

          <div className="form-group">
            <label className="form-label" htmlFor="eventName">Event Name</label>
            <input
              id="eventName"
              type="text"
              className="form-input"
              placeholder="e.g. React Native Course"
              value={form.eventName}
              onChange={(e) => setField({ eventName: e.target.value })}
            />
          </div>

          <div className="form-group">
            <label className="form-label" htmlFor="eventDatetime">Date and Time of Event</label>
            <input
              id="eventDatetime"
              type="datetime-local"
              className="form-input"
              value={form.eventDatetime}
              onChange={(e) => setField({ eventDatetime: e.target.value })}
            />
          </div>

          <div className="form-group">
            <label className="form-label" htmlFor="file-upload">Upload Document (PDF/JPEG)</label>
            <div className="file-upload">
              <input
                id="file-upload"
                ref={fileInputRef}
                type="file"
                accept=".pdf,.jpg,.jpeg,.png"
                onChange={handleFileChange}
              />
              {file ? (
                <>
                  <FileText size={40} className="file-icon" aria-hidden="true" />
                  <p style={{ color: 'var(--text-primary)', fontWeight: 500, marginTop: '0.5rem' }}>{file.name}</p>
                  <p style={{ color: 'var(--text-secondary)', fontSize: '0.875rem' }}>Click to change file</p>
                </>
              ) : (
                <>
                  <Upload size={40} className="file-icon" aria-hidden="true" />
                  <p style={{ color: 'var(--text-primary)', fontWeight: 500, marginTop: '0.5rem' }}>Click or drag file here</p>
                  <p style={{ color: 'var(--text-secondary)', fontSize: '0.875rem' }}>Supports PDF, JPG, PNG</p>
                </>
              )}
            </div>
          </div>
        </fieldset>

        {error && <div className="error-message" role="alert">{error}</div>}

        {pending ? (
          <div className="cap-warning" role="alert">
            <p className="cap-warning-title">
              <AlertTriangle size={18} aria-hidden="true" /> This entry will not be fully counted
              ({pending.result.counted} of {pending.result.raw} points)
            </p>
            <ul>
              {pending.result.reasons.map((r) => (
                <li key={r}>{r}</li>
              ))}
            </ul>
            <div className="cap-warning-actions">
              <button
                type="button"
                className="btn-submit"
                disabled={loading}
                onClick={() => save(pending.fields, pending.uploadable)}
              >
                {loading ? 'Uploading...' : 'Save anyway (kept as excess)'}
              </button>
              <button type="button" className="btn-view" disabled={loading} onClick={() => setPending(null)}>
                Cancel
              </button>
            </div>
          </div>
        ) : (
          <button
            type="submit"
            className="btn-submit"
            disabled={loading || draft.errors.length > 0 || !file}
          >
            {loading ? 'Uploading...' : 'Save Certificate'}
          </button>
        )}
      </form>
    </div>
  );
}
