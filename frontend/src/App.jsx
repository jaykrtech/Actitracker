// frontend/src/App.jsx
import { useState, useEffect } from 'react';
import { Home, BarChart2 } from 'lucide-react';
import { listEntries } from './lib/entriesApi';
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
      const entries = await listEntries();
      setCertificates(entries);
      // numeric columns can arrive as strings, so coerce before summing
      const sumPoints = entries.reduce((sum, entry) => sum + Number(entry.points), 0);
      setTotalPoints(sumPoints);
    } catch (err) {
      setError(err.message);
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
