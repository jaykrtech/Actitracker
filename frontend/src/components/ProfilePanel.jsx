import { useState } from 'react';
import { saveProfile, validateProfile } from '../lib/profileApi';
import rules from '../rules/rulesData';

function ProfilePanel({ profile, onSaved, onCancel }) {
  const [entryType, setEntryType] = useState(profile.entryType ?? '');
  const [year, setYear] = useState(profile.admissionYear != null ? String(profile.admissionYear) : '');
  const [errors, setErrors] = useState([]);
  const [saving, setSaving] = useState(false);

  const handleSave = async (e) => {
    e.preventDefault();
    const admissionYear = year.trim() === '' ? null : Number(year);
    const problems = validateProfile({ entryType, admissionYear }, new Date().getFullYear());
    if (problems.length > 0) {
      setErrors(problems);
      return;
    }
    setSaving(true);
    setErrors([]);
    try {
      await saveProfile({ entryType, admissionYear });
      await onSaved();
    } catch (err) {
      setErrors([err.message || 'Could not save your profile. Please try again.']);
    } finally {
      setSaving(false);
    }
  };

  return (
    <form className="panel profile-panel" onSubmit={handleSave}>
      <h3>Your profile</h3>
      <div className="profile-options">
        <label>
          <input type="radio" name="entryType" value="regular" checked={entryType === 'regular'} onChange={() => setEntryType('regular')} />
          {' '}Regular ({rules.targets.regular} points)
        </label>
        <label>
          <input type="radio" name="entryType" value="lateral" checked={entryType === 'lateral'} onChange={() => setEntryType('lateral')} />
          {' '}Lateral entry ({rules.targets.lateral} points)
        </label>
      </div>
      <label>
        Year of admission{' '}
        <input type="number" value={year} onChange={(e) => setYear(e.target.value)} min="2000" step="1" />
      </label>
      {errors.map((m) => <div className="error-message" role="alert" key={m}>{m}</div>)}
      <div className="profile-actions">
        <button type="submit" className="btn-submit" disabled={saving}>{saving ? 'Saving…' : 'Save'}</button>
        <button type="button" className="btn-view" onClick={onCancel} disabled={saving}>Cancel</button>
      </div>
    </form>
  );
}

export default ProfilePanel;
