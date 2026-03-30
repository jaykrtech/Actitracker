import { useState } from 'react';
import { Upload, FileText } from 'lucide-react';
import api from '../api';

export default function UploadForm({ onUploadSuccess }) {
  const [title, setTitle] = useState('');
  const [points, setPoints] = useState('');
  const [dateOfEvent, setDateOfEvent] = useState('');
  const [file, setFile] = useState(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');

  const handleFileChange = (e) => {
    if (e.target.files[0]) {
      setFile(e.target.files[0]);
      setError('');
    }
  };

  const handleSubmit = async (e) => {
    e.preventDefault();
    
    if (!title || !points || !dateOfEvent || !file) {
      setError('Please fill in all fields and select a file.');
      return;
    }

    setLoading(true);
    setError('');

    const formData = new FormData();
    formData.append('title', title);
    formData.append('points', points);
    formData.append('dateOfEvent', dateOfEvent);
    formData.append('file', file);

    try {
      await api.post('/upload', formData, {
        headers: {
          'Content-Type': 'multipart/form-data',
        },
      });
      
      setTitle('');
      setPoints('');
      setDateOfEvent('');
      setFile(null);
      // Reset file input visually
      document.getElementById('file-upload').value = '';
      
      onUploadSuccess();
    } catch (err) {
      console.error(err);
      setError(err.response?.data?.error || 'Failed to upload certificate. Please try again.');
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
          <label className="form-label" htmlFor="title">Certificate Title</label>
          <input
            id="title"
            type="text"
            className="form-input"
            placeholder="e.g. React Native Course"
            value={title}
            onChange={(e) => setTitle(e.target.value)}
          />
        </div>

        <div className="form-group">
          <label className="form-label" htmlFor="points">Activity Points</label>
          <input
            id="points"
            type="number"
            className="form-input"
            placeholder="e.g. 10"
            min="1"
            value={points}
            onChange={(e) => setPoints(e.target.value)}
          />
        </div>

        <div className="form-group">
          <label className="form-label" htmlFor="dateOfEvent">Date of Event</label>
          <input
            id="dateOfEvent"
            type="date"
            className="form-input"
            value={dateOfEvent}
            onChange={(e) => setDateOfEvent(e.target.value)}
          />
        </div>

        <div className="form-group">
          <label className="form-label">Upload Document (PDF/JPEG)</label>
          <div className="file-upload">
            <input
              id="file-upload"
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
          disabled={loading || !title || !points || !dateOfEvent || !file}
        >
          {loading ? 'Uploading...' : 'Save Certificate'}
        </button>
      </form>
    </div>
  );
}
