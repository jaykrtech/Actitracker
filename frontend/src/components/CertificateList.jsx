// frontend/src/components/CertificateList.jsx
import { useState } from 'react';
import { ExternalLink, Trash2, CalendarDays } from 'lucide-react';
import { deleteEntry, getViewUrl } from '../lib/entriesApi';

export default function CertificateList({ certificates, onCertificateDelete }) {
  const [confirmingId, setConfirmingId] = useState(null);
  const [busyId, setBusyId] = useState(null);
  const [errors, setErrors] = useState({}); // entry id -> message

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
                  <CalendarDays size={14} />
                  {new Date(cert.event_datetime).toLocaleString()}
                </p>
              </div>
              <span className="points-badge">{cert.points} pts</span>
            </div>

            <button
              onClick={() => handleView(cert)}
              className="btn-view"
              disabled={busy}
            >
              <ExternalLink size={18} /> View Document
            </button>

            {confirmingId === cert.id ? (
              <>
                <button
                  onClick={() => handleDelete(cert)}
                  className="btn-view btn-delete"
                  disabled={busy}
                >
                  <Trash2 size={18} /> {busy ? 'Deleting...' : 'Confirm delete'}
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
                <Trash2 size={18} /> Delete
              </button>
            )}

            {errors[cert.id] && <div className="error-message">{errors[cert.id]}</div>}
          </div>
        );
      })}
    </div>
  );
}
