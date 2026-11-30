// Per-academic-year points (G5). Pure: `today` is passed in.

const STUDY_YEARS = { regular: 4, lateral: 3 };

export function academicYearOf(date, startMonth) {
  const y = date.getFullYear();
  return date.getMonth() + 1 >= startMonth ? y : y - 1;
}

export function academicYearLabel(startYear) {
  return `${startYear}–${String((startYear + 1) % 100).padStart(2, '0')}`;
}

export function pointsByAcademicYear(
  entries,
  evaluation,
  { admissionYear, entryType, startMonth, minimum, today },
) {
  const length = STUDY_YEARS[entryType] ?? STUDY_YEARS.regular;
  const currentYear = academicYearOf(today, startMonth);
  const lastYear = Math.min(admissionYear + length - 1, currentYear);

  const years = [];
  for (let y = admissionYear; y <= lastYear; y += 1) {
    years.push({ label: academicYearLabel(y), startYear: y, counted: 0, meetsMinimum: false, inProgress: y === currentYear });
  }
  const byStart = new Map(years.map((y) => [y.startYear, y]));

  let outsideCount = 0;
  for (const entry of entries) {
    const date = new Date(entry.event_datetime);
    if (Number.isNaN(date.getTime())) continue;
    const year = byStart.get(academicYearOf(date, startMonth));
    if (!year) {
      outsideCount += 1;
      continue;
    }
    year.counted += Number(evaluation.results?.[entry.id]?.counted ?? 0);
  }

  for (const y of years) {
    y.counted = Math.round(y.counted * 10) / 10;
    y.meetsMinimum = y.counted >= minimum;
  }
  return { years, outsideCount };
}
