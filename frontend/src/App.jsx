// frontend/src/App.jsx
import { useState, useEffect, useMemo } from 'react';
import { Home, BarChart2 } from 'lucide-react';
import { listEntries } from './lib/entriesApi';
import rules from './rules/rulesData';
import { evaluateEntries } from './rules/engine';
import UploadForm from './components/UploadForm';
import CertificateList from './components/CertificateList';
import RadialGauge from './components/RadialGauge'; // Import RadialGauge
import AuthGate from './components/AuthGate';

function Dashboard() {
  const [certificates, setCertificates] = useState([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const evaluation = useMemo(
    () => evaluateEntries(certificates, rules, { target: rules.targets.regular }),
    [certificates],
  );

  const fetchCertificates = async () => {
    setLoading(true);
    setError('');
    try {
      const entries = await listEntries();
      setCertificates(entries);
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
        <UploadForm entries={certificates} onUploadSuccess={handleUploadSuccess} />
      </div>

      <div className="right-panel-area">
        {/* Radial Gauge Component */}
        <RadialGauge 
          currentPoints={evaluation.totals.counted}
          targetPoints={rules.targets.regular}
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
          <CertificateList certificates={certificates} results={evaluation.results} onCertificateDelete={fetchCertificates} />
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
