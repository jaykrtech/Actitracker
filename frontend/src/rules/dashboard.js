// Pure view-model helper for the dashboard. No point maths: counted values come from the engine.

const byDateDesc = (a, b) => new Date(b.event_datetime) - new Date(a.event_datetime);

export function groupByCategory(entries, evaluation, rules) {
  const results = evaluation?.results ?? {};
  const byCategory = evaluation?.totals?.byCategory ?? {};
  const known = new Set((rules.categories || []).map((c) => c.id));

  const invalid = [];
  const valid = {};
  for (const entry of entries || []) {
    const status = results[entry.id]?.status;
    if (status === 'invalid' || !status || !known.has(entry.category_id)) {
      invalid.push(entry);
    } else {
      (valid[entry.category_id] ||= []).push(entry);
    }
  }

  const categories = [];
  const emptyCategories = [];
  for (const category of rules.categories || []) {
    const list = valid[category.id];
    if (list && list.length > 0) {
      categories.push({
        category,
        counted: byCategory[category.id] ?? 0,
        cap: category.cap,
        entries: [...list].sort(byDateDesc),
      });
    } else {
      emptyCategories.push({ id: category.id, label: category.label, cap: category.cap });
    }
  }

  return { categories, invalid: [...invalid].sort(byDateDesc), emptyCategories };
}
