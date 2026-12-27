// Data for the rulebook screen: the rules together with what one student has.
// Pure: no React. Rules come from prepareRules(), totals from
// evaluateSubmissions(). Points and caps are never written here.
import { toTenths } from '../rules/engine.js';
import { MAX_AWARD, activityKey, criteriaCeilingTenths } from './points.js';

const fromTenths = (tenths) => tenths / 10;

// More points than any cap, so per unit criteria are limited by the room only.
const mostTenths = (criteria) => (criteria.point_type === 'perUnit'
  ? Math.floor((MAX_AWARD * 10) / toTenths(criteria.step)) * toTenths(criteria.step)
  : criteriaCeilingTenths(criteria));

const active = (items) => items.filter((item) => !item.retired);

const room = (cap, counted) => ({ cap, counted, room_left: fromTenths(Math.max(0, toTenths(cap) - toTenths(counted))) });

/**
 * Categories in display order, the full ones last. Retired items are left out,
 * and so are activities and categories with nothing left under them.
 *
 * room_left of a category also respects its group; `group` shows which cap it
 * is. up_to of a criteria is the most a NEW piece of work would add now. A
 * later stage of work that already counts would add less.
 */
export function buildRulebook(rules, totals) {
  const categories = active(rules.categories).map((category) => {
    const groupRow = rules.groupById.get(category.group_id);
    const group = groupRow
      ? { id: groupRow.id, label: groupRow.label, ...room(groupRow.cap, totals.by_group[groupRow.id]) }
      : null;
    const own = room(category.cap, totals.by_category[category.id]);
    const roomLeft = Math.min(own.room_left, group?.room_left ?? Infinity);

    const activities = active(category.activities).map((activity) => {
      const inActivity = room(activity.cap, totals.by_activity[activityKey(category.id, activity.id)]);
      const activityRoom = Math.min(inActivity.room_left, roomLeft);
      return {
        id: activity.id,
        label: activity.label,
        ...inActivity,
        room_left: activityRoom,
        stages: activity.stages,
        criteria: active(activity.criteria).map((criteria) => ({
          id: criteria.id,
          label: criteria.label,
          point_type: criteria.point_type,
          // fixed: the points. assessed: the most that can be given. perUnit: null.
          points: criteria.points,
          points_per_unit: criteria.points_per_unit,
          unit: criteria.unit,
          min_units: criteria.min_units,
          up_to: Math.min(fromTenths(mostTenths(criteria)), activityRoom),
        })),
      };
    }).filter((activity) => activity.criteria.length > 0);

    return { id: category.id, label: category.label, ...own, room_left: roomLeft, full: roomLeft === 0, group, activities };
  }).filter((category) => category.activities.length > 0);

  return [...categories.filter((c) => !c.full), ...categories.filter((c) => c.full)];
}

const plain = (text) => text.trim().replace(/\s+/g, ' ').toLowerCase();

/**
 * The part of a rulebook whose names contain the text, ignoring case and extra
 * spaces. A match on a category or an activity keeps everything under it.
 */
export function searchRulebook(rulebook, text) {
  const wanted = plain(text);
  const matches = (item) => plain(item.label).includes(wanted);
  const under = (items, key, inner) => items
    .map((item) => (matches(item) ? item : { ...item, [key]: inner(item[key]) }))
    .filter((item) => item[key].length > 0);

  return under(rulebook, 'activities', (activities) =>
    under(activities, 'criteria', (criteria) => criteria.filter(matches)));
}
