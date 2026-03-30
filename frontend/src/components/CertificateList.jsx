import { Calendar, ExternalLink, FileText, Trash2 } from 'lucide-react';

// Detects if a Cloudinary URL points to a PDF (raw) or an image
function getViewerUrl(fileUrl) {
  if (!fileUrl) return '#';
  const isPdf = fileUrl.includes('/raw/upload/') || fileUrl.toLowerCase().endsWith('.pdf');
  if (isPdf) {
    // Use Google Docs Viewer to render PDFs inline in the browser
    return `https://docs.google.com/viewer?url=${encodeURIComponent(fileUrl)}&embedded=true`;
  }
  return fileUrl;
}

export default function CertificateList({ certificates, loading, onDelete }) {
  if (loading) {
    return (
      <div className="panel">
        <h2 className="panel-title">Recent Certificates</h2>
        <div className="empty-state">
          <p>Loading certificates...</p>
        </div>
      </div>
    );
  }

  return (
    <div className="panel">
      <h2 className="panel-title">Recent Certificates</h2>
      
      {certificates.length === 0 ? (
        <div className="empty-state">
          <p>No certificates uploaded yet.</p>
          <p style={{ fontSize: '0.875rem', marginTop: '0.5rem' }}>Add your first certificate to start tracking points!</p>
        </div>
      ) : (
        <div className="certificate-grid">
          {certificates.map((cert) => {
            const isPdf = cert.fileUrl?.includes('/raw/upload/') || cert.fileUrl?.toLowerCase().endsWith('.pdf');
            const viewerUrl = getViewerUrl(cert.fileUrl);

            return (
              <div key={cert._id} className="certificate-card">
                <div className="card-header">
                  <div>
                    <h3 className="card-title">{cert.title}</h3>
                    <div className="card-date">
                      <Calendar size={14} />
                      {new Date(cert.dateOfEvent || cert.createdAt).toLocaleDateString()}
                    </div>
                  </div>
                  <span className="points-badge">+{cert.points} pts</span>
                </div>

                <div style={{ display: 'flex', gap: '0.5rem', marginTop: 'auto' }}>
                  <a
                    href={viewerUrl}
                    target="_blank"
                    rel="noopener noreferrer"
                    className="btn-view"
                    style={{ flex: 1 }}
                  >
                    <FileText size={16} />
                    View Document
                  </a>
                  <a
                    href={cert.fileUrl}
                    target="_blank"
                    rel="noopener noreferrer"
                    className="btn-view"
                    title="Download"
                    style={{ flex: 'none', padding: '0.6rem 0.75rem' }}
                  >
                    <ExternalLink size={16} />
                  </a>
                  <button
                    onClick={() => onDelete(cert._id)}
                    className="btn-view btn-delete"
                    title="Delete"
                    style={{ flex: 'none', padding: '0.6rem 0.75rem', color: 'var(--error)' }}
                  >
                    <Trash2 size={16} />
                  </button>
                </div>
              </div>
            );
          })}
        </div>
      )}
    </div>
  );
}
