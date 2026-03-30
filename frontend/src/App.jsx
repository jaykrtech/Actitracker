import { useState, useEffect } from 'react';
import { Award, Activity } from 'lucide-react';
import api from './api';
import UploadForm from './components/UploadForm';
import CertificateList from './components/CertificateList';
import './index.css';

function App() {
  const [certificates, setCertificates] = useState([]);
  const [totalPoints, setTotalPoints] = useState(0);
  const [loading, setLoading] = useState(true);

  const fetchCertificates = async () => {
    try {
      setLoading(true);
      const response = await api.get('/certificates');
      const data = response.data;
      setCertificates(data);
      
      // Calculate total points
      const sum = data.reduce((acc, curr) => acc + curr.points, 0);
      setTotalPoints(sum);
    } catch (error) {
      console.error('Failed to fetch certificates:', error);
    } finally {
      setLoading(false);
    }
  };

  const handleDelete = async (id) => {
    if (!window.confirm('Are you sure you want to delete this certificate? This action cannot be undone.')) {
      return;
    }

    try {
      await api.delete(`/certificates/${id}`);
      // Refresh the certificates list after successful deletion
      fetchCertificates();
    } catch (error) {
      console.error('Failed to delete certificate:', error);
      alert('Failed to delete certificate. Please try again.');
    }
  };

  useEffect(() => {
    fetchCertificates();
  }, []);

  return (
    <div className="app-container">
      <header className="header">
        <h1>Actitracker</h1>
        <p>Track your student activity points and certificates</p>
      </header>

      <aside>
        <div className="stats-container panel">
          <div className="stats-icon">
            <Award size={48} />
          </div>
          <div className="stats-info">
            <h3>Total Points</h3>
            <p>{totalPoints}</p>
          </div>
        </div>
        
        <UploadForm onUploadSuccess={fetchCertificates} />
      </aside>

      <main>
        <CertificateList 
          certificates={certificates} 
          loading={loading} 
          onDelete={handleDelete} 
        />
      </main>
    </div>
  );
}

export default App;
