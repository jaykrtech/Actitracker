// frontend/src/components/CertificateList.jsx
import { useState } from 'react';
import { ExternalLink, Trash2, CalendarDays, Pencil } from 'lucide-react';
import { deleteEntry, getViewUrl, updateEntry } from '../lib/entriesApi';
import { toLocalInputValue, fromLocalInputValue, formatEventDate } from '../lib/datetime';
import rules from '../rules/rulesData';
import { findCriteria } from '../rules/engine';

const STATUS_LABELS = {
  counted: 'Counted',
  partial: 'Partial',
  excess: 'Excess',
  superseded: 'Superseded',
  invalid: 'Invalid',
};

export default function CertificateList({ certificates, results, onCertificateDelete }) {
  const [confirmingId, setConfirmingId] = useState(null);
  const [busyId, setBusyId] = useState(null);
  const [errors, setErrors] = useState({}); // entry id -> message

  const [editingId, setEditingId] = useState(null);
  const [editForm, setEditForm] = useState({ name: '', datetime: '' });
  const [editError, setEditError] = useState('');

  const setError = (id, message) => setErrors((prev) => ({ ...prev, [id]: message }));

  const handleView = async (entry) => {
    setError(entry.id, '');
    // Open the tab synchronously (inside the click) so popup blockers allow it.
    const newTab = window.open('', '_blank');
    if (newTab) newTab.opener = null;
    setBusyId(entry.id);
    try {
      const url = await getViewUrl(entry.file_path);
      if (newTab) {
        newTab.location.href = url;
      } else {
        setError(entry.id, 'Your browser blocked the new tab. Allow pop-ups for this site and try again.');
      }
    } catch (err) {
      if (newTab) newTab.close();
      setError(entry.id, err.message);
    } finally {
      setBusyId(null);
    }
  };

  const startEdit = (entry) => {
    setError(entry.id, '');
    setEditError('');
    setConfirmingId(null);
    setEditForm({
      name: entry.event_name,
      datetime: toLocalInputValue(entry.event_datetime) ?? '',
    });
    setEditingId(entry.id);
  };

  const cancelEdit = () => {
    setEditingId(null);
    setEditError('');
  };

  const handleSave = async (entry) => {
    const name = editForm.name.trim();
    if (!name) {
      setEditError('Event name is required.');
      return;
    }
    if (!editForm.datetime) {
      setEditError('Date and time of the event are required.');
      return;
    }
    const iso = fromLocalInputValue(editForm.datetime);
    if (!iso) {
      setEditError('Date and time of the event are not valid.');
      return;
    }
    setEditError('');
    setBusyId(entry.id);
    try {
      await updateEntry(entry.id, { event_name: name, event_datetime: iso });
      setEditingId(null);
      onCertificateDelete(); // Refresh the list (same path as delete)
    } catch (err) {
      setEditError(err.message);
    } finally {
      setBusyId(null);
    }
  };

  const handleDelete = async (entry) => {
    setError(entry.id, '');
    setBusyId(entry.id);
    try {
      await deleteEntry(entry);
      setConfirmingId(null);
      onCertificateDelete(); // Refresh the list
    } catch (err) {
      setError(entry.id, err.message);
    } finally {
      setBusyId(null);
    }
  };

  return (
    <div className="certificate-grid">
      {certificates.map((cert, index) => {
        const busy = busyId === cert.id;
        const found = findCriteria(rules, cert.category_id, cert.activity_id, cert.criteria_id);
        const labels = [
          found.category?.label ?? cert.category_id,
          found.activity?.label ?? cert.activity_id,
          found.criteria?.label ?? cert.criteria_id,
        ].filter(Boolean);
        const result = results?.[cert.id];
        return (
          <div
            className="certificate-card"
            key={cert.id}
            style={{ animationDelay: `${index * 0.1}s` }} // Staggered animation delay
          >
            <div className="card-header">
              <div>
                <h3 className="card-title">{cert.event_name}</h3>
                <p className="card-date">
                  <CalendarDays size={14} aria-hidden="true" />
                  {formatEventDate(cert.event_datetime)}
                </p>
              </div>
              <span className="points-badge">{cert.points} pts</span>
            </div>

            <p className="card-labels">{labels.join(' › ')}</p>

            {result && (
              <div className="card-status">
                <span className={`status-badge status-${result.status}`}>{STATUS_LABELS[result.status]}</span>
                {result.status !== 'counted' && result.status !== 'invalid' && (
                  <span className="status-counted">counted {result.counted} of {result.raw}</span>
                )}
                {result.reasons.length > 0 && (
                  <p className="status-reasons">{result.reasons.join(' ')}</p>
                )}
              </div>
            )}

            <button
              onClick={() => handleView(cert)}
              className="btn-view"
              disabled={busy}
            >
              <ExternalLink size={18} aria-hidden="true" /> View Document
            </button>

            {editingId === cert.id ? (
              <div className="edit-area">
                <label className="form-label" htmlFor={`edit-name-${cert.id}`}>Event name</label>
                <input
                  id={`edit-name-${cert.id}`}
                  className="form-input"
                  type="text"
                  value={editForm.name}
                  onChange={(e) => setEditForm((f) => ({ ...f, name: e.target.value }))}
                  disabled={busy}
                />
                <label className="form-label" htmlFor={`edit-dt-${cert.id}`}>Date and time of event</label>
                <input
                  id={`edit-dt-${cert.id}`}
                  className="form-input"
                  type="datetime-local"
                  value={editForm.datetime}
                  onChange={(e) => setEditForm((f) => ({ ...f, datetime: e.target.value }))}
                  disabled={busy}
                />
                {editError && <div className="error-message" role="alert">{editError}</div>}
                <button onClick={() => handleSave(cert)} className="btn-view" disabled={busy}>
                  {busy ? 'Saving...' : 'Save'}
                </button>
                <button onClick={cancelEdit} className="btn-view" disabled={busy}>Cancel</button>
                <p className="section-note">
                  To change category or role, delete this entry and add it again with the certificate.
                </p>
              </div>
            ) : (
              <button onClick={() => startEdit(cert)} className="btn-view" disabled={busy}>
                <Pencil size={18} aria-hidden="true" /> Edit
              </button>
            )}

            {confirmingId === cert.id ? (
              <>
                <button
                  onClick={() => handleDelete(cert)}
                  className="btn-view btn-delete"
                  disabled={busy}
                >
                  <Trash2 size={18} aria-hidden="true" /> {busy ? 'Deleting...' : 'Confirm delete'}
                </button>
                <button
                  onClick={() => setConfirmingId(null)}
                  className="btn-view"
                  disabled={busy}
                >
                  Cancel
                </button>
              </>
            ) : (
              <button
                onClick={() => {
                  setError(cert.id, '');
                  setConfirmingId(cert.id);
                }}
                className="btn-view btn-delete" // Reusing btn-view for base styling, adding btn-delete
                disabled={busy}
              >
                <Trash2 size={18} aria-hidden="true" /> Delete
              </button>
            )}

            {errors[cert.id] && <div className="error-message" role="alert">{errors[cert.id]}</div>}
          </div>
        );
      })}
    </div>
  );
}
