// Fails if rule set version 1 in the database differs from rulesData.js.
// Reads the output of rules_dump.sql from stdin. Run through run.sh.
import { readFileSync } from 'node:fs';
import { rules } from '../../frontend/src/rules/rulesData.js';

const VERSION = 1;
const EXPECTED_COUNTS = { categories: 18, activities: 21, criteria: 46 };
const problems = [];

// A field this script does not know must not be ignored silently.
function onlyKnown(object, known, where) {
  for (const key of Object.keys(object)) {
    if (!known.includes(key)) problems.push(`${where}: unknown field "${key}" in rulesData.js`);
  }
}

// ---- rulesData.js in the shape of the tables ----

// academicYearStartMonth is left out on purpose: v2 keeps dates in academic_years.
onlyKnown(rules, ['categories', 'groups', 'targets', 'yearlyMinimum', 'academicYearStartMonth'], 'rules');
onlyKnown(rules.targets, ['regular', 'lateral'], 'targets');

const file = {
  set: [{
    version: VERSION,
    status: 'published',
    regular_target: rules.targets.regular,
    lateral_target: rules.targets.lateral,
    yearly_minimum: rules.yearlyMinimum,
  }],
  groups: Object.entries(rules.groups).map(([id, g], i) => {
    onlyKnown(g, ['label', 'cap'], `group ${id}`);
    return { rule_set_version: VERSION, id, label: g.label, cap: g.cap, display_order: i + 1 };
  }),
  categories: [],
  activities: [],
  criteria: [],
};

const CRITERIA_FIELDS = {
  fixed: ['points'],
  assessed: ['max'],
  perUnit: ['pointsPerUnit', 'unit', 'minUnits', 'step'],
};

rules.categories.forEach((c, ci) => {
  onlyKnown(c, ['id', 'label', 'cap', 'group', 'retired', 'activities'], c.id);
  file.categories.push({
    rule_set_version: VERSION,
    id: c.id,
    label: c.label,
    cap: c.cap,
    group_id: c.group,
    retired: c.retired ?? false,
    display_order: ci + 1,
  });
  c.activities.forEach((a, ai) => {
    onlyKnown(a, ['id', 'label', 'cap', 'stages', 'retired', 'criteria'], `${c.id}/${a.id}`);
    file.activities.push({
      rule_set_version: VERSION,
      category_id: c.id,
      id: a.id,
      label: a.label,
      cap: a.cap,
      stages: a.stages,
      retired: a.retired ?? false,
      display_order: ai + 1,
    });
    a.criteria.forEach((k, ki) => {
      onlyKnown(k, ['id', 'label', 'type', 'retired', ...(CRITERIA_FIELDS[k.type] ?? [])], `${c.id}/${a.id}/${k.id}`);
      file.criteria.push({
        rule_set_version: VERSION,
        category_id: c.id,
        activity_id: a.id,
        id: k.id,
        label: k.label,
        point_type: k.type,
        points: k.points ?? k.max ?? null,
        points_per_unit: k.pointsPerUnit ?? null,
        unit: k.unit ?? null,
        min_units: k.minUnits ?? null,
        // Not in rulesData.js, version 1 defaults: step 1 without a step of its own,
        // award_mode, report_required and photos_required.
        step: k.step ?? 1,
        award_mode: 'up_to_max',
        report_required: false,
        photos_required: false,
        retired: k.retired ?? false,
        display_order: ki + 1,
      });
    });
  });
});

// ---- compare ----

const dump = JSON.parse(readFileSync(0, 'utf8'));
const database = { ...dump, set: dump.set ? [dump.set] : [] };
const keyOf = (row) => [row.category_id, row.activity_id, row.id ?? row.version].filter((p) => p !== undefined).join('/');
const show = (value) => (value === undefined ? 'nothing' : JSON.stringify(value));

for (const table of Object.keys(file)) {
  const inFile = new Map(file[table].map((row) => [keyOf(row), row]));
  const inDatabase = new Map((database[table] ?? []).map((row) => [keyOf(row), row]));
  for (const key of new Set([...inFile.keys(), ...inDatabase.keys()])) {
    const f = inFile.get(key);
    const d = inDatabase.get(key);
    if (!f || !d) {
      problems.push(`${table} ${key}: only in ${f ? 'rulesData.js' : 'the database'}`);
      continue;
    }
    for (const field of new Set([...Object.keys(f), ...Object.keys(d)])) {
      if (f[field] !== d[field]) {
        problems.push(`${table} ${key}: ${field} is ${show(d[field])} in the database, ${show(f[field])} in rulesData.js`);
      }
    }
  }
}

for (const [table, count] of Object.entries(EXPECTED_COUNTS)) {
  const got = (database[table] ?? []).length;
  if (got !== count) problems.push(`${table}: expected ${count} rows, the database has ${got}`);
}

if (problems.length > 0) {
  console.error(`FAILED: the seeded rules differ from rulesData.js:\n  ${problems.join('\n  ')}`);
  process.exit(1);
}
console.log(`ok - seeded rules match rulesData.js (${Object.entries(EXPECTED_COUNTS).map(([t, n]) => `${n} ${t}`).join(', ')})`);
