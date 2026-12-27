// Graduation planner: the fewest new submissions that reach the target within
// every cap. Pure: no React. Rules come from prepareRules(), totals from
// evaluateSubmissions(). Works in whole tenths of a point.
//
// Why "take the biggest gain first" finds the fewest: caps are nested (an
// activity is inside one category, a category inside at most one group). So
// the total does not depend on the order, and an item never gains more after
// another one was taken. The tests compare it with trying everything.
import { scalePointsPerUnit, toTenths } from '../rules/engine.js';
import { activityKey, criteriaCeilingTenths } from './points.js';

const MOST_UNITS = 1000000000; // the limit of submissions.units
const PPU_PER_TENTH = 1000; // scalePointsPerUnit() counts in 1/10000 of a point

const fromTenths = (tenths) => tenths / 10;

/** Active criteria that are not skipped, in rulebook order. */
function usableItems(rules, skip) {
  const skipped = new Set(skip);
  const usable = (key, row) => !row.retired && !skipped.has(key);
  return rules.categories.filter((c) => usable(c.id, c)).flatMap((category) =>
    category.activities.filter((a) => usable(activityKey(category.id, a.id), a)).flatMap((activity) =>
      activity.criteria.filter((k) => usable(`${activityKey(category.id, activity.id)}/${k.id}`, k)).map((criteria) => ({
        category,
        activity,
        criteria,
        most: criteriaCeilingTenths(criteria, MOST_UNITS),
        // The caps this item uses up.
        caps: [
          `activity ${activityKey(category.id, activity.id)}`,
          `category ${category.id}`,
          ...(category.group_id ? [`group ${category.group_id}`] : []),
        ],
      }))));
}

/** What is left under every cap, in tenths. */
function roomLeft(rules, totals) {
  const left = (cap, counted) => Math.max(0, toTenths(cap) - toTenths(counted));
  return new Map([
    ...rules.groups.map((g) => [`group ${g.id}`, left(g.cap, totals.by_group[g.id])]),
    ...rules.categories.flatMap((c) => [
      [`category ${c.id}`, left(c.cap, totals.by_category[c.id])],
      ...c.activities.map((a) => {
        const key = activityKey(c.id, a.id);
        return [`activity ${key}`, left(a.cap, totals.by_activity[key])];
      }),
    ]),
  ]);
}

const gainOf = (item, room, worth = item.most) => Math.min(worth, ...item.caps.map((cap) => room.get(cap)));

function take(item, room, gain) {
  for (const cap of item.caps) room.set(cap, room.get(cap) - gain);
}

/** The most that `steps` more submissions can add. */
function bestGain(items, startRoom, steps = Infinity) {
  const room = new Map(startRoom);
  let total = 0;
  for (let step = 0; step < steps; step += 1) {
    let best = null;
    let bestItemGain = 0;
    for (const item of items) {
      const gain = gainOf(item, room);
      if (gain > bestItemGain) [best, bestItemGain] = [item, gain];
    }
    if (!best) break;
    take(best, room, bestItemGain);
    total += bestItemGain;
  }
  return total;
}

// The fewest steps that add `needed`. It must be possible.
function fewestSteps(items, room, needed) {
  let steps = 0;
  while (bestGain(items, room, steps) < needed) steps += 1;
  return steps;
}

/** The smallest whole number of units worth at least `points` tenths. */
function unitsFor(criteria, points) {
  const step = toTenths(criteria.step);
  const worth = Math.ceil(points / step) * step;
  return Math.max(criteria.min_units, Math.ceil((worth * PPU_PER_TENTH) / scalePointsPerUnit(criteria.points_per_unit)));
}

/**
 * totals: from evaluateSubmissions() for the approved submissions.
 * target: points to reach, normally totals.target.
 * skip: ids the student does not want, as "category", "category/activity" or
 *   "category/activity/criteria".
 *
 * Returns
 *   reached  the total is already there, so steps is empty
 *   possible the target can be reached
 *   highest  the most the student can reach with everything that is not skipped
 *   total    the total after the steps, if each gets its full points
 *   steps    in rulebook order: { category_id, activity_id, criteria_id, units,
 *            points_up_to, counts }. Every step is NEW work, not a later stage
 *            of something submitted. Empty if the target is not possible.
 *
 * Of all plans with the fewest submissions it is the first one in rulebook
 * order. A per unit step asks for the fewest units that are enough when the
 * other steps get their full points.
 */
export function planToTarget({ rules, totals, target, skip = [] }) {
  const items = usableItems(rules, skip);
  const room = roomLeft(rules, totals);
  const have = toTenths(totals.counted);
  let needed = toTenths(target) - have;

  const highest = have + bestGain(items, room);
  const answer = { reached: needed <= 0, possible: highest >= toTenths(target), highest: fromTenths(highest) };
  const steps = [];
  if (answer.reached || !answer.possible) return { ...answer, total: totals.counted, steps };

  for (let left = fewestSteps(items, room, needed); left > 0; left -= 1) {
    // The first item after which the remaining steps are still enough.
    for (const item of items) {
      const most = gainOf(item, room);
      const after = new Map(room);
      take(item, after, most);
      if (most + bestGain(items, after, left - 1) < needed) continue;

      const { criteria } = item;
      let worth = item.most;
      let units = null;
      if (criteria.point_type === 'perUnit') {
        units = fewestUnits(items, item, room, left - 1, needed);
        worth = criteriaCeilingTenths(criteria, units);
      }
      const counts = gainOf(item, room, worth);
      take(item, room, counts);
      needed -= counts;
      steps.push({
        category_id: item.category.id,
        activity_id: item.activity.id,
        criteria_id: criteria.id,
        units,
        points_up_to: fromTenths(worth),
        counts: fromTenths(counts),
      });
      break;
    }
  }
  return { ...answer, total: fromTenths(have + steps.reduce((sum, s) => sum + toTenths(s.counts), 0)), steps };
}

// Fewer units leave more room for the other steps, so what is needed from this
// step cannot simply be subtracted. More units never make the plan worse, so
// the smallest number of points is found by halving.
function fewestUnits(items, item, room, otherSteps, needed) {
  const enough = (points) => {
    const gain = gainOf(item, room, criteriaCeilingTenths(item.criteria, unitsFor(item.criteria, points)));
    const after = new Map(room);
    take(item, after, gain);
    return gain + bestGain(items, after, otherSteps) >= needed;
  };
  let low = 1;
  let high = gainOf(item, room);
  while (low < high) {
    const middle = Math.floor((low + high) / 2);
    if (enough(middle)) high = middle;
    else low = middle + 1;
  }
  return unitsFor(item.criteria, low);
}
