// frontend/src/components/CertificateList.jsx
import React from 'react';
import { ExternalLink, Trash2, CalendarDays } from 'lucide-react';
import api from '../api';

export default function CertificateList({ certificates, onCertificateDelete }) {
  const handleDelete = async (id, title) => {
    if (window.confirm(`Are you sure you want to delete "${title}"?`)) {
      try {
        await api.delete(`/certificates/${id}`);
        onCertificateDelete(); // Refresh the list
      } catch (err) {
        console.error('Error deleting certificate:', err);
        alert('Failed to delete certificate.');
      }
    }
  };

  const isPdf = (fileUrl) => fileUrl && fileUrl.toLowerCase().endsWith('.pdf');

  return (
    <div className="certificate-grid">
      {certificates.map((cert, index) => (
        <div 
          className="certificate-card" 
          key={cert.id}
          style={{ animationDelay: `${index * 0.1}s` }} // Staggered animation delay
        >
          <div className="card-header">
            <div>
              <h3 className="card-title">{cert.title}</h3>
              <p className="card-date">
                <CalendarDays size={14} /> 
                {new Date(cert.date_of_event || cert.dateOfEvent).toLocaleDateString()}
              </p>
            </div>
            <span className="points-badge">{cert.points} pts</span>
          </div>

          <a 
            href={isPdf(cert.fileUrl) ? `https://docs.google.com/viewer?url=${encodeURIComponent(cert.fileUrl)}&embedded=true` : cert.fileUrl}
            target="_blank" 
            rel="noopener noreferrer" 
            className="btn-view"
          >
            <ExternalLink size={18} /> {isPdf(cert.fileUrl) ? 'View Document' : 'View Image'}
          </a>
          
          <button 
            onClick={() => handleDelete(cert.id, cert.title)} 
            className="btn-view btn-delete" // Reusing btn-view for base styling, adding btn-delete
          >
            <Trash2 size={18} /> Delete
          </button>
        </div>
      ))}
    </div>
  );
}
