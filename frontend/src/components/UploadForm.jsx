import { useState } from 'react';
import { Upload, FileText } from 'lucide-react';
import imageCompression from 'browser-image-compression';
import api from '../api';

// Helper function to convert File/Blob to Base64
const fileToBase64 = (file) => {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.readAsDataURL(file);
    reader.onload = () => resolve(reader.result);
    reader.onerror = (error) => reject(error);
  });
};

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

    let fileToProcess = file; // Start with the original file

    // Check if the file is an image and compress it
    if (file.type === 'image/png' || file.type === 'image/jpeg') {
      try {
        const compressedFile = await imageCompression(file, {
          maxSizeMB: 0.15, // Max 150KB
          maxWidthOrHeight: 1920, // Max width/height to maintain aspect ratio
          useExif: true, // default for exif orientation.
          fileType: file.type, // to keep original format
        });
        console.log('Original file size:', file.size / 1024, 'KB');
        console.log('Compressed file size:', compressedFile.size / 1024, 'KB');
        fileToProcess = compressedFile; // Use compressed file if successful
      } catch (compressionError) {
        console.error('Image compression failed:', compressionError);
        // If compression fails, proceed with the original file (fileToProcess remains original 'file')
      }
    }

    // Convert the file (original or compressed) to Base64
    let base64File;
    try {
      base64File = await fileToBase64(fileToProcess);
    } catch (base64Error) {
      console.error('File to Base64 conversion failed:', base64Error);
      setError('Failed to process file for upload.');
      setLoading(false);
      return;
    }

    // Create the payload for the backend
    const payload = {
      title,
      points: Number(points),
      dateOfEvent,
      file: base64File, // Base64 encoded file
      fileName: file.name, // Original file name
      fileType: file.type, // Original file type
    };

    try {
      // Send the JSON payload to the backend
      await api.post('/upload', payload);
      
      setTitle('');
      setPoints('');
      setDateOfEvent('');
      setFile(null);
      document.getElementById('file-upload').value = ''; // Reset file input visually
      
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