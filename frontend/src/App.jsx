// frontend/src/App.jsx
import { useState, useEffect } from 'react';
import { Home, BarChart2 } from 'lucide-react';
import api from './api';
import UploadForm from './components/UploadForm';
import CertificateList from './components/CertificateList';
import RadialGauge from './components/RadialGauge'; // Import RadialGauge
import AuthGate from './components/AuthGate';

function Dashboard() {
  const [certificates, setCertificates] = useState([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [totalPoints, setTotalPoints] = useState(0); // State for total points
  const targetPointsGoal = 100; // Define a target goal for the gauge

  const fetchCertificates = async () => {
    setLoading(true);
    setError('');
    try {
      const response = await api.get('/certificates');
      setCertificates(response.data);
      // Calculate total points
      const sumPoints = response.data.reduce((sum, cert) => sum + cert.points, 0);
      setTotalPoints(sumPoints);
    } catch (err) {
      console.error('Error fetching certificates:', err);
      setError('Failed to load certificates. Please try again.');
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    fetchCertificates();
  }, []);

  const handleUploadSuccess = () => {
    fetchCertificates(); // Refresh list after successful upload
  };

  return (
    <div className="app-container">
      <header className="header">
        <h1>Actitracker</h1>
        <p>Your personal certificate and activity point tracker.</p>
      </header>

      {/* Main Content Area */}
      <div className="left-panel-area">
        <UploadForm onUploadSuccess={handleUploadSuccess} />
      </div>

      <div className="right-panel-area">
        {/* Radial Gauge Component */}
        <RadialGauge 
          currentPoints={totalPoints} 
          targetPoints={targetPointsGoal} 
          label="Total Points Progress" 
        />

        {error && <div className="error-message panel">{error}</div>}

        <h2 className="panel-title" style={{ marginTop: '2rem' }}>
          <BarChart2 size={24} /> Your Certificates
        </h2>
        {loading ? (
          <div className="panel empty-state">Loading certificates...</div>
        ) : certificates.length === 0 ? (
          <div className="panel empty-state">No certificates uploaded yet.</div>
        ) : (
          <CertificateList certificates={certificates} onCertificateDelete={fetchCertificates} />
        )}
      </div>
    </div>
  );
}

function App() {
  return (
    <AuthGate>
      <Dashboard />
    </AuthGate>
  );
}

export default App;
