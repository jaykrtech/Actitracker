// frontend/src/App.jsx
import { useState, useEffect, useMemo } from 'react';
import { BarChart2 } from 'lucide-react';
import { listEntries } from './lib/entriesApi';
import rules from './rules/rulesData';
import { evaluateEntries } from './rules/engine';
import { groupByCategory } from './rules/dashboard';
import UploadForm from './components/UploadForm';
import CertificateList from './components/CertificateList';
import RadialGauge from './components/RadialGauge'; // Import RadialGauge
import { pointsByAcademicYear } from './rules/yearly';
import AuthGate from './components/AuthGate';

function Dashboard({ profile, openProfile }) {
  const entryType = profile.entryType ?? 'regular';
  const target = rules.targets[entryType];
  const [certificates, setCertificates] = useState([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const evaluation = useMemo(
    () => evaluateEntries(certificates, rules, { target }),
    [certificates, target],
  );

  const grouped = useMemo(
    () => groupByCategory(certificates, evaluation, rules),
    [certificates, evaluation],
  );
  const yearly = useMemo(
    () => (profile.admissionYear == null
      ? null
      : pointsByAcademicYear(certificates, evaluation, {
        admissionYear: profile.admissionYear,
        entryType,
        startMonth: rules.academicYearStartMonth,
        minimum: rules.yearlyMinimum,
        today: new Date(),
      })),
    [certificates, evaluation, profile.admissionYear, entryType],
  );
  const [showEmpty, setShowEmpty] = useState(false);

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

      {(profile.entryType == null || profile.admissionYear == null) && (
        <div className="panel profile-banner">
          <span>Set up your profile so your target and yearly progress are correct.</span>
          <button className="btn-view" onClick={openProfile}>Set up profile</button>
        </div>
      )}

      {/* Main Content Area */}
      <div className="left-panel-area">
        <UploadForm entries={certificates} onUploadSuccess={handleUploadSuccess} />
      </div>

      <div className="right-panel-area">
        {/* Radial Gauge Component */}
        <RadialGauge 
          currentPoints={evaluation.totals.counted}
          targetPoints={target}
          label="Total Points Progress" 
        />

        <div className="summary-stats">
          <div className="stat"><span className="stat-value">{evaluation.totals.counted}</span><span className="stat-label">Counted</span></div>
          <div className="stat"><span className="stat-value">{evaluation.totals.excess}</span><span className="stat-label">Excess (not counted)</span></div>
          <div className="stat"><span className="stat-value">{evaluation.totals.remaining}</span><span className="stat-label">Remaining to target</span></div>
        </div>

        {yearly && (
          <section className="category-section yearly-progress">
            <div className="category-header"><h3>Yearly progress</h3></div>
            <ul>
              {yearly.years.map((y) => (
                <li key={y.startYear} className={!y.meetsMinimum && !y.inProgress ? 'year-warning' : ''}>
                  <span>{y.label}: {y.counted} / {rules.yearlyMinimum}</span>
                  {y.inProgress && <span className="tag-progress">in progress</span>}
                  {!y.meetsMinimum && !y.inProgress && <span> Below the {rules.yearlyMinimum}-point yearly minimum</span>}
                </li>
              ))}
            </ul>
            {yearly.outsideCount > 0 && (
              <p className="section-note">
                {yearly.outsideCount} {yearly.outsideCount === 1 ? 'entry is' : 'entries are'} dated outside your study years.
              </p>
            )}
          </section>
        )}

        <h2 className="panel-title" style={{ marginTop: '2rem' }}>
          <BarChart2 size={24} aria-hidden="true" /> Your Certificates
        </h2>
        {loading ? (
          <div className="panel empty-state">Loading certificates...</div>
        ) : error ? (
          <div className="error-message panel" role="alert">
            <p>{error}</p>
            <button className="btn-view" onClick={fetchCertificates}>Try again</button>
          </div>
        ) : certificates.length === 0 ? (
          <div className="panel empty-state">No certificates uploaded yet.</div>
        ) : (
          <>
            {grouped.categories.map(({ category, counted, cap, entries }) => (
              <section className="category-section" key={category.id}>
                <div className="category-header">
                  <h3>{category.label}</h3>
                  <span className="category-count">{counted} / {cap}</span>
                </div>
                <div className="progress-track">
                  <div
                    className="progress-fill"
                    style={{ width: `${cap > 0 ? Math.min((counted / cap) * 100, 100) : 0}%` }}
                  />
                </div>
                <CertificateList certificates={entries} results={evaluation.results} onCertificateDelete={fetchCertificates} />
              </section>
            ))}

            {grouped.invalid.length > 0 && (
              <section className="category-section needs-attention">
                <div className="category-header"><h3>Needs attention</h3></div>
                <p className="section-note">
                  These entries don't match the current rules and count 0 points. Delete and re-add them.
                </p>
                <CertificateList certificates={grouped.invalid} results={evaluation.results} onCertificateDelete={fetchCertificates} />
              </section>
            )}
          </>
        )}

        {!loading && !error && grouped.emptyCategories.length > 0 && (
          <div className="empty-categories">
            <button className="btn-toggle" onClick={() => setShowEmpty((v) => !v)}>
              {grouped.emptyCategories.length} {grouped.emptyCategories.length === 1 ? 'category' : 'categories'} with no entries yet {showEmpty ? '▲' : '▼'}
            </button>
            {showEmpty && (
              <ul>
                {grouped.emptyCategories.map((c) => (
                  <li key={c.id}><span>{c.label}</span><span>0 / {c.cap}</span></li>
                ))}
              </ul>
            )}
          </div>
        )}
      </div>
    </div>
  );
}

function App() {
  return (
    <AuthGate>
      {(props) => <Dashboard {...props} />}
    </AuthGate>
  );
}

export default App;
