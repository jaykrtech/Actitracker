// Pure rules engine. Implements docs/RULES.md section 3.
// No Supabase, no React, no Date.now(). Rules are passed in as a parameter.
// All point arithmetic is done in integer tenths of a point to avoid floating-point drift.

export const PPU_SCALE = 10000; // pointsPerUnit is scaled to an integer with 4 decimals

// Integer tenths of a point (e.g. 3.8 -> 38). Math.round absorbs floating-point drift.
export function toTenths(points) {
  return Math.round(Number(points) * 10);
}

// pointsPerUnit as an integer scaled by PPU_SCALE (e.g. 0.0001 -> 1).
export function scalePointsPerUnit(pointsPerUnit) {
  return Math.round(Number(pointsPerUnit) * PPU_SCALE);
}

const fromTenths = (t) => t / 10;

const isBlank = (v) => v === null || v === undefined || (typeof v === 'string' && v.trim() === '');

/**
 * Look up a category/activity/criteria by id. Retired items are still found.
 * Missing parts are null and `error` explains the first missing one.
 */
export function findCriteria(rules, categoryId, activityId, criteriaId) {
  const category = (rules.categories || []).find((c) => c.id === categoryId) || null;
  if (!category) {
    return { category: null, activity: null, criteria: null, error: `Unknown category "${categoryId}"` };
  }
  const activity = category.activities.find((a) => a.id === activityId) || null;
  if (!activity) {
    return {
      category,
      activity: null,
      criteria: null,
      error: `Unknown activity "${activityId}" in category "${categoryId}"`,
    };
  }
  const criteria = activity.criteria.find((c) => c.id === criteriaId) || null;
  if (!criteria) {
    return {
      category,
      activity,
      criteria: null,
      error: `Unknown criteria "${criteriaId}" in activity "${activityId}"`,
    };
  }
  return { category, activity, criteria, error: null };
}

function invalid(error) {
  return { tenths: null, error };
}

// Raw points in tenths for an entry whose criteria is already known (RULES.md section 3 step 2).
function rawTenths(entry, criteria) {
  if (criteria.type === 'fixed') {
    return { tenths: toTenths(criteria.points), error: null };
  }

  if (criteria.type === 'assessed') {
    if (isBlank(entry.points)) return invalid('Points are required');
    const p = Number(entry.points);
    if (!Number.isFinite(p)) return invalid(`Points "${entry.points}" is not a number`);
    const t = Math.round(p * 10);
    if (Math.abs(p * 10 - t) > 1e-9) return invalid(`Points ${p} must be a multiple of 0.1`);
    if (t < 0 || t > toTenths(criteria.max)) {
      return invalid(`Points ${p} must be between 0 and ${criteria.max}`);
    }
    return { tenths: t, error: null };
  }

  if (criteria.type === 'perUnit') {
    const minUnits = criteria.minUnits ?? 1;
    if (isBlank(entry.units)) return invalid(`Number of ${criteria.unit} is required`);
    const units = Number(entry.units);
    if (!Number.isSafeInteger(units) || units < minUnits) {
      return invalid(`Number of ${criteria.unit} must be a whole number of at least ${minUnits}`);
    }
    // points = floor(units * ppu / step) * step, all in integers.
    const ppu = scalePointsPerUnit(criteria.pointsPerUnit);
    const stepT = toTenths(criteria.step);
    const num = units * ppu * 10;
    const den = PPU_SCALE * stepT;
    const blocks = (num - (num % den)) / den;
    return { tenths: blocks * stepT, error: null };
  }

  return invalid(`Unknown point type "${criteria.type}"`);
}

/** Raw (uncapped) points for one entry. `error` is set when the entry is invalid. */
export function getRawPoints(entry, rules) {
  const { criteria, error } = findCriteria(rules, entry.category_id, entry.activity_id, entry.criteria_id);
  if (error) return { raw: null, error };
  const r = rawTenths(entry, criteria);
  if (r.error) return { raw: null, error: r.error };
  return { raw: fromTenths(r.tenths), error: null };
}

// ---- ordering helpers ----

function timeKey(value) {
  const t = Date.parse(value);
  return Number.isNaN(t) ? Infinity : t; // unparseable dates sort last
}

function compareValues(a, b) {
  if (a === b) return 0;
  return a < b ? -1 : 1;
}

function compareIds(a, b) {
  if (typeof a === 'number' && typeof b === 'number') return compareValues(a, b);
  return compareValues(String(a), String(b));
}

// Ascending: event_datetime, then created_at, then id.
function compareChrono(a, b) {
  return (
    compareValues(timeKey(a.event_datetime), timeKey(b.event_datetime)) ||
    compareValues(timeKey(a.created_at), timeKey(b.created_at)) ||
    compareIds(a.id, b.id)
  );
}

// ---- main ----

/**
 * Evaluate all of a user's entries against the rules (RULES.md section 3).
 * Returns per-entry results keyed by entry id, plus totals.
 */
export function evaluateEntries(entries, rules, { target } = {}) {
  const results = {};
  const valid = []; // { entry, rawT, category, activity }

  // Step 1 + 2: validate and compute raw points.
  for (const entry of entries) {
    const { category, activity, criteria, error } = findCriteria(
      rules,
      entry.category_id,
      entry.activity_id,
      entry.criteria_id,
    );
    const r = error ? { tenths: null, error } : rawTenths(entry, criteria);
    if (r.error) {
      results[entry.id] = { status: 'invalid', raw: 0, counted: 0, excess: 0, reasons: [r.error] };
    } else {
      valid.push({ entry, rawT: r.tenths, category, activity });
    }
  }

  // Step 3: stage groups (union-find over supersedes_id links).
  const staged = new Map(); // id -> item, only activities with stages: true
  for (const item of valid) {
    if (item.activity.stages) staged.set(String(item.entry.id), item);
  }
  const parent = new Map();
  for (const id of staged.keys()) parent.set(id, id);
  const find = (id) => {
    let root = id;
    while (parent.get(root) !== root) root = parent.get(root);
    let cur = id;
    while (parent.get(cur) !== root) {
      const next = parent.get(cur);
      parent.set(cur, root);
      cur = next;
    }
    return root;
  };
  for (const [id, item] of staged) {
    const sup = item.entry.supersedes_id;
    if (isBlank(sup)) continue;
    const target_ = staged.get(String(sup));
    if (!target_ || String(sup) === id) continue;
    if (target_.category.id !== item.category.id || target_.activity.id !== item.activity.id) continue;
    parent.set(find(id), find(String(sup)));
  }
  const groups = new Map();
  for (const [id, item] of staged) {
    const root = find(id);
    if (!groups.has(root)) groups.set(root, []);
    groups.get(root).push(item);
  }
  const superseded = new Set();
  for (const members of groups.values()) {
    if (members.length < 2) continue;
    let head = members[0];
    for (const m of members.slice(1)) {
      if (m.rawT !== head.rawT ? m.rawT > head.rawT : compareChrono(m.entry, head.entry) > 0) head = m;
    }
    for (const m of members) {
      if (m === head) continue;
      superseded.add(m.entry.id);
      results[m.entry.id] = {
        status: 'superseded',
        raw: fromTenths(m.rawT),
        counted: 0,
        excess: 0,
        reasons: [`Replaced by a higher stage: "${head.entry.event_name}"`],
      };
    }
  }

  // Step 4: remaining entries in event order, so earlier events use up the caps first.
  const remaining = valid.filter((v) => !superseded.has(v.entry.id));
  remaining.sort((a, b) => compareChrono(a.entry, b.entry));

  // Step 5: apply caps.
  const used = { activity: new Map(), category: new Map(), group: new Map() };
  const usedOf = (kind, key) => used[kind].get(key) || 0;

  for (const { entry, rawT, category, activity } of remaining) {
    const groupDef = category.group ? rules.groups?.[category.group] : null;
    const caps = [
      { kind: 'activity', key: `${category.id}/${activity.id}`, name: 'Activity', label: activity.label, capT: toTenths(activity.cap) },
      { kind: 'category', key: category.id, name: 'Category', label: category.label, capT: toTenths(category.cap) },
    ];
    if (groupDef) {
      caps.push({ kind: 'group', key: category.group, name: 'Group', label: groupDef.label, capT: toTenths(groupDef.cap) });
    }
    for (const c of caps) c.usedT = usedOf(c.kind, c.key);

    const available = Math.min(...caps.map((c) => Math.max(0, c.capT - c.usedT)));
    const countedT = Math.min(rawT, available);
    const excessT = rawT - countedT;

    let status = 'counted';
    if (excessT > 0) status = countedT > 0 ? 'partial' : 'excess';

    const reasons = [];
    if (excessT > 0) {
      for (const c of caps) {
        if (Math.max(0, c.capT - c.usedT) === available) {
          reasons.push(
            `${c.name} "${c.label}" maximum is ${fromTenths(c.capT)}; ${fromTenths(c.usedT)} already counted before this entry.`,
          );
        }
      }
    }

    for (const c of caps) used[c.kind].set(c.key, c.usedT + countedT);

    results[entry.id] = {
      status,
      raw: fromTenths(rawT),
      counted: fromTenths(countedT),
      excess: fromTenths(excessT),
      reasons,
    };
  }

  // Step 6: totals.
  let countedTotalT = 0;
  let excessTotalT = 0;
  const byCategoryT = {};
  const byGroupT = {};
  for (const c of rules.categories || []) byCategoryT[c.id] = 0;
  for (const g of Object.keys(rules.groups || {})) byGroupT[g] = 0;

  for (const { entry, category } of remaining) {
    const r = results[entry.id];
    const cT = toTenths(r.counted);
    countedTotalT += cT;
    excessTotalT += toTenths(r.excess);
    byCategoryT[category.id] += cT;
    if (category.group && category.group in byGroupT) byGroupT[category.group] += cT;
  }

  const mapFrom = (obj) => Object.fromEntries(Object.entries(obj).map(([k, v]) => [k, fromTenths(v)]));
  const counted = fromTenths(countedTotalT);

  return {
    results,
    totals: {
      counted,
      excess: fromTenths(excessTotalT),
      remaining:
        typeof target === 'number' ? fromTenths(Math.max(0, toTenths(target) - countedTotalT)) : null,
      byCategory: mapFrom(byCategoryT),
      byGroup: mapFrom(byGroupT),
    },
  };
}
