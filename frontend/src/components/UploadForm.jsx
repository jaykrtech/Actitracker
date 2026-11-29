import { useState, useRef } from 'react';
import { Upload, FileText } from 'lucide-react';
import imageCompression from 'browser-image-compression';
import { createEntry } from '../lib/entriesApi';

const ALLOWED_TYPES = ['application/pdf', 'image/jpeg', 'image/png'];
const MAX_FILE_BYTES = 2 * 1024 * 1024; // 2 MB, matches the bucket limit
const MAX_POINTS = 20;

export default function UploadForm({ onUploadSuccess }) {
  const [eventName, setEventName] = useState('');
  const [points, setPoints] = useState('');
  const [eventDatetime, setEventDatetime] = useState('');
  const [file, setFile] = useState(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const fileInputRef = useRef(null);

  const handleFileChange = (e) => {
    if (e.target.files[0]) {
      setFile(e.target.files[0]);
      setError('');
    }
  };

  const handleSubmit = async (e) => {
    e.preventDefault();

    const trimmedName = eventName.trim();
    if (!trimmedName || points === '' || !eventDatetime || !file) {
      setError('Please fill in all fields and select a file.');
      return;
    }

    const pointsNumber = Number(points);
    if (!Number.isFinite(pointsNumber) || pointsNumber < 0 || pointsNumber > MAX_POINTS) {
      setError(`Points must be between 0 and ${MAX_POINTS}.`);
      return;
    }
    if (!Number.isInteger(pointsNumber * 2)) {
      setError('Points must be a multiple of 0.5.');
      return;
    }

    if (!ALLOWED_TYPES.includes(file.type)) {
      setError('Only PDF, JPG or PNG files are allowed.');
      return;
    }

    setLoading(true);
    setError('');

    try {
      let fileToUpload = file;
      if (file.type === 'image/png' || file.type === 'image/jpeg') {
        try {
          fileToUpload = await imageCompression(file, {
            maxSizeMB: 0.15, // Max 150KB
            maxWidthOrHeight: 1920,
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
      const uploadable = new File([fileToUpload], file.name, { type: file.type });

      await createEntry({
        file: uploadable,
        eventName: trimmedName,
        points: pointsNumber,
        eventDatetime,
      });

      setEventName('');
      setPoints('');
      setEventDatetime('');
      setFile(null);
      if (fileInputRef.current) fileInputRef.current.value = '';

      onUploadSuccess();
    } catch (err) {
      setError(err.message || 'Failed to upload certificate. Please try again.');
    } finally {
      setLoading(false);
    }
  };

  return (
    <div className="panel">
      <h2 className="panel-title">
        <Upload size={24} /> Add New Certificate
      </h2>

      <form onSubmit={handleSubmit}>
        <div className="form-group">
          <label className="form-label" htmlFor="eventName">Event Name</label>
          <input
            id="eventName"
            type="text"
            className="form-input"
            placeholder="e.g. React Native Course"
            value={eventName}
            onChange={(e) => setEventName(e.target.value)}
          />
        </div>

        <div className="form-group">
          <label className="form-label" htmlFor="points">Activity Points</label>
          <input
            id="points"
            type="number"
            className="form-input"
            placeholder="e.g. 10"
            min="0"
            max={MAX_POINTS}
            step="0.5"
            value={points}
            onChange={(e) => setPoints(e.target.value)}
          />
        </div>

        <div className="form-group">
          <label className="form-label" htmlFor="eventDatetime">Date and Time of Event</label>
          <input
            id="eventDatetime"
            type="datetime-local"
            className="form-input"
            value={eventDatetime}
            onChange={(e) => setEventDatetime(e.target.value)}
          />
        </div>

        <div className="form-group">
          <label className="form-label">Upload Document (PDF/JPEG)</label>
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
                <FileText size={40} className="file-icon" />
                <p style={{ color: 'var(--text-primary)', fontWeight: 500, marginTop: '0.5rem' }}>{file.name}</p>
                <p style={{ color: 'var(--text-secondary)', fontSize: '0.875rem' }}>Click to change file</p>
              </>
            ) : (
              <>
                <Upload size={40} className="file-icon" />
                <p style={{ color: 'var(--text-primary)', fontWeight: 500, marginTop: '0.5rem' }}>Click or drag file here</p>
                <p style={{ color: 'var(--text-secondary)', fontSize: '0.875rem' }}>Supports PDF, JPG, PNG</p>
              </>
            )}
          </div>
        </div>

        {error && <div className="error-message">{error}</div>}

        <button
          type="submit"
          className="btn-submit"
          disabled={loading || !eventName.trim() || points === '' || !eventDatetime || !file}
        >
          {loading ? 'Uploading...' : 'Save Certificate'}
        </button>
      </form>
    </div>
  );
}
