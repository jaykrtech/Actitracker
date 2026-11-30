import { findCriteria, getRawPoints } from './engine.js';

// Pure helpers for the add-entry form. No React, no Supabase.
// Point calculation and validation are delegated to engine.js (findCriteria, getRawPoints).

// Database limit on entries.points (RULES.md "What gets stored"). Not a rule cap.
export const MAX_STORED_POINTS = 20;

const isBlank = (v) => v === null || v === undefined || String(v).trim() === '';
const active = (item) => item && !item.retired;

/**
 * Selectable (non-retired) options for the dependent dropdowns.
 * Children of a missing or retired parent are empty.
 */
export function getSelectableOptions(rules, { categoryId, activityId } = {}) {
  const categories = (rules.categories || []).filter(active);
  const category = categories.find((c) => c.id === categoryId) || null;
  const activities = category ? category.activities.filter(active) : [];
  const activity = activities.find((a) => a.id === activityId) || null;
  const criteria = activity ? activity.criteria.filter(active) : [];
  return { categories, activities, criteria };
}

/**
 * Turn form state into the exact fields to insert, a points preview and a list of errors.
 *
 * formState: { categoryId, activityId, criteriaId, eventName, points, units, eventDatetime, supersedesId }
 * returns:   { fields, previewPoints, errors }
 *   previewPoints is the uncapped raw points, or null when it cannot be worked out.
 */
export function buildDraft(formState, rules) {
  const { categoryId, activityId, criteriaId, eventName, points, units, eventDatetime, supersedesId } = formState;
  const errors = [];

  const fields = {
    category_id: categoryId || null,
    activity_id: activityId || null,
    criteria_id: criteriaId || null,
    event_name: (eventName ?? '').trim(),
    points: null,
    units: null,
    event_datetime: eventDatetime || null,
    supersedes_id: null,
  };

  if (!fields.event_name) errors.push('Event name is required');
  if (isBlank(eventDatetime)) errors.push('Date and time of the event are required');
  else if (Number.isNaN(Date.parse(eventDatetime))) errors.push('Date and time of the event are not valid');

  if (!categoryId) {
    errors.push('Select a category');
    return { fields, previewPoints: null, errors };
  }
  if (!activityId) {
    errors.push('Select an activity');
    return { fields, previewPoints: null, errors };
  }
  if (!criteriaId) {
    errors.push('Select a role or criteria');
    return { fields, previewPoints: null, errors };
  }

  const { category, activity, criteria, error } = findCriteria(rules, categoryId, activityId, criteriaId);
  if (error) {
    errors.push(error);
    return { fields, previewPoints: null, errors };
  }
  if (category.retired || activity.retired || criteria.retired) {
    errors.push('This category, activity or criteria is no longer available for new entries');
    return { fields, previewPoints: null, errors };
  }

  if (activity.stages && !isBlank(supersedesId)) fields.supersedes_id = supersedesId;

  // Only the input that belongs to this point type is used.
  const probe = {
    category_id: categoryId,
    activity_id: activityId,
    criteria_id: criteriaId,
    points: criteria.type === 'assessed' ? points : null,
    units: criteria.type === 'perUnit' ? units : null,
  };
  const { raw, error: rawError } = getRawPoints(probe, rules);
  if (rawError) {
    errors.push(rawError);
    return { fields, previewPoints: null, errors };
  }

  if (criteria.type === 'perUnit') {
    fields.units = Number(units);
    fields.points = Math.min(raw, MAX_STORED_POINTS);
  } else {
    fields.points = raw;
  }

  return { fields, previewPoints: raw, errors };
}
