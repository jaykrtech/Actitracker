// Reads a class list that was already turned into rows of cell values.
// Pure: saves nothing, reads no file.
//
// Phone numbers must never leave this file. So no message quotes a cell, and
// every text that is returned goes through withoutPhones() first.

const HEADERS = {
  serial: ['SLNO', 'SINO', 'SNO', 'SRNO', 'SERIALNO', 'SERIALNUMBER'],
  usn: ['USN', 'USNNO', 'USNNUMBER', 'STUDENTUSN'],
  name: ['NAME', 'FULLNAME', 'STUDENTNAME', 'STUDENTSNAME', 'NAMEOFSTUDENT', 'NAMEOFTHESTUDENT'],
  proctor: ['PROCTOR', 'PROCTORS', 'PROCTORNAME', 'PROCTORSNAME', 'PROCTORINITIALS', 'NAMEOFPROCTOR', 'NAMEOFTHEPROCTOR'],
  email: ['EMAIL', 'EMAILID', 'EMAILADDRESS', 'MAILID', 'COLLEGEEMAIL', 'COLLEGEEMAILID', 'STUDENTEMAIL', 'STUDENTEMAILID'],
};
// Read by nobody, so they need no exact name: phone, mobile and any other column.
const NEEDED = ['usn', 'name', 'proctor', 'email'];
const COLUMN_NAMES = { serial: 'serial number', usn: 'USN', name: 'name', proctor: 'proctor', email: 'email' };

// ---- text ----

/** One cell as trimmed text on one line. Anything that is not plain data is empty. */
function text(cell) {
  if (typeof cell !== 'string' && typeof cell !== 'number') return '';
  return String(cell).normalize('NFKC').replace(/[\u200B-\u200D\u2060\uFEFF]/g, '').replace(/\s+/g, ' ').trim();
}

// Seven or more digits with no letter between them, as in +91 99999-99999.
const PHONE = /[+(]*\d(?:[^\p{L}\d]*\d){6,}\)?/gu;
const withoutPhones = (value) => value.replace(PHONE, ' ').replace(/\s+/g, ' ').trim();

const lettersOf = (value) => value.toUpperCase().replace(/[^A-Z]/g, '');

// ---- top of the sheet ----

const headerOf = (cell) => {
  const letters = lettersOf(text(cell));
  return Object.keys(HEADERS).find((column) => HEADERS[column].includes(letters)) ?? null;
};

// A row is the header if it names the USN column and at least one other.
function readHeader(row) {
  const found = row.map(headerOf);
  if (!found.includes('usn') || new Set(found.filter(Boolean)).size < 2) return null;
  return found;
}

function headerError(found, rowNumber) {
  const missing = NEEDED.filter((column) => !found.includes(column));
  if (missing.length > 0) {
    return `Row ${rowNumber} looks like the header, but it has no column for: ${missing.map((c) => COLUMN_NAMES[c]).join(', ')}.`;
  }
  const twice = NEEDED.filter((column) => found.filter((f) => f === column).length > 1);
  if (twice.length > 0) {
    return `Row ${rowNumber} looks like the header, but more than one column could be the ${twice.map((c) => COLUMN_NAMES[c]).join(' and the ')}.`;
  }
  return null;
}

const ROMAN = { I: 1, II: 2, III: 3, IV: 4, V: 5, VI: 6, VII: 7, VIII: 8 };
const NUMERAL = '(VIII|VII|VI|IV|V|III|II|I|[1-8])(?:ST|ND|RD|TH)?';
const toNumber = (m) => ROMAN[m[1]] ?? Number(m[1]);

// The one value that all matches agree on. Two different ones are no answer.
const onlyOne = (values) => (new Set(values).size === 1 ? values[0] : null);

const matchesIn = (lines, pattern, toValue) => lines.flatMap((line) => [...line.matchAll(new RegExp(pattern, 'gu'))].map(toValue));

// "SEM: III" is the clearest form. Without one, "III SEM" and "SEM III".
function readNumbered(lines, label) {
  const end = '(?![\\p{L}\\d])';
  const clear = matchesIn(lines, `\\b${label}\\b\\s*:\\s*${NUMERAL}${end}`, toNumber);
  if (clear.length > 0) return onlyOne(clear);
  return onlyOne([
    ...matchesIn(lines, `(?<![\\p{L}\\d])${NUMERAL}[\\s.-]*${label}\\b`, toNumber),
    // In "II YEAR IV SEM" the IV belongs to SEM, not to YEAR.
    ...matchesIn(lines, `\\b${label}\\b[\\s.-]*${NUMERAL}${end}(?!\\s*(?:SEM|YEAR))`, toNumber),
  ]);
}

const LABEL_ONLY = /^(?:BRANCH|DEPARTMENT|DEPT\.?|SEM(?:ESTER)?|(?:ACADEMIC )?YEAR)\s*[:–—-]?$/i;

function readTitle(rows) {
  // A row becomes one line with "|" between its cells, except after a cell that
  // is only a label: its value is in the next cell. Merged cells may repeat
  // their text.
  const lines = rows.map((row) => [...new Set(row.map(text).filter(Boolean))]
    .map((cell) => (LABEL_ONLY.test(cell) ? `${cell.replace(/\s*[:–—-]$/, '')}: ` : `${cell} | `)).join(''));
  const upper = lines.map((line) => line.toUpperCase());

  const semester = readNumbered(upper, 'SEM(?:ESTER)?');
  const yearOfStudy = readNumbered(upper, 'YEAR');
  const academicYear = onlyOne(matchesIn(upper, '(?<!\\d)(20\\d\\d)\\s*[-–—/]\\s*(?:20)?(\\d\\d)(?!\\d)',
    (m) => ((Number(m[1]) + 1) % 100 === Number(m[2]) ? `${m[1]}-${m[2]}` : null)));

  // The branch runs to the next label, comma or bracket, or the end.
  const until = '(?=\\s*(?:[,;|()]|\\b(?:SEM(?:ESTER)?|SECTION|SEC|YEAR|ACADEMIC|BATCH)\\b|(?<![\\p{L}\\d])(?:20\\d\\d|[1-8](?:ST|ND|RD|TH)|[IV]+\\s+(?:SEM|YEAR))|$))';
  const branchBy = (label) => onlyOne(lines
    .flatMap((line) => [...line.matchAll(new RegExp(`${label}\\s*(\\S.*?)${until}`, 'giu'))])
    .map((m) => withoutPhones(m[1]).replace(/[\s.:–—-]+$/u, ''))
    .filter((branch) => /\p{L}/u.test(branch)));
  const branch = branchBy('\\bBRANCH\\b\\s*[:–—-]') ?? branchBy('\\b(?:DEPARTMENT|DEPT)\\b\\.?\\s*(?:OF\\b|[:–—-])');

  return { semester, academic_year: academicYear, year_of_study: yearOfStudy, branch };
}

// ---- sections ----

// A section heading fills its row with one text, for example "Section - A".
// Returns a letter, '?' for a section that cannot be read, or null.
function readSection(row) {
  const values = [...new Set(row.map(text).filter(Boolean))];
  if (values.length === 0) return null;
  const all = values.join(' ').toUpperCase();
  if (values.length === 1) {
    const m = /^['"]?([A-V])['"]?$/.exec(all)
      ?? /^(?:SECTION|SEC)[\s.:–—-]*['"]?([A-V])['"]?$/.exec(all)
      ?? /^['"]?([A-V])['"]?[\s.:–—-]*(?:SECTION|SEC)\.?$/.exec(all);
    if (m) return m[1];
  }
  return /\b(?:SECTION|SEC)\b/.test(all) ? '?' : null;
}

// ---- proctors ----

/** Case, dots and spaces make no difference: "K.R.S", "k r s" and "KRS" are one. */
const proctorKey = (name) => name.toUpperCase().replace(/[.\s]/g, '');

const wordsOf = (name) => name.toUpperCase().split(/[.\s]+/).filter((w) => w && !/^(?:DR|PROF|MR|MRS|MS)$/.test(w));

// Changes of one letter: added, missing, different, or two swapped.
function oneLetterApart(a, b) {
  if (Math.abs(a.length - b.length) > 1 || a === b) return false;
  let start = 0;
  while (start < a.length && a[start] === b[start]) start += 1;
  let end = 0;
  while (end < Math.min(a.length, b.length) - start && a.at(-1 - end) === b.at(-1 - end)) end += 1;
  const restA = a.slice(start, a.length - end);
  const restB = b.slice(start, b.length - end);
  return (restA.length <= 1 && restB.length <= 1)
    || (restA.length === 2 && restB.length === 2 && restA[0] === restB[1] && restA[1] === restB[0]);
}

// "KRS" can be a word or three initials.
const readings = (words) => (words.length === 1 && words[0].length <= 5 ? [words, [...words[0]]] : [words]);

const sameInitials = (a, b) => readings(a).some((x) => readings(b).some((y) =>
  x.length === y.length && x.length > 1 && x.every((word, i) => word.startsWith(y[i]) || y[i].startsWith(word))));

function closeProctors(a, b) {
  const [wordsA, wordsB] = [wordsOf(a.name), wordsOf(b.name)];
  const [plainA, plainB] = [wordsA.join(''), wordsB.join('')];
  if (plainA === plainB) return 'The names differ only in a title.';
  if (sameInitials(wordsA, wordsB)) return 'One could be the initials of the other.';
  if (Math.max(plainA.length, plainB.length) >= 3 && oneLetterApart(plainA, plainB)) return 'The names differ in one letter.';
  return null;
}

// ---- students ----

const EMAIL = /^[^@\s]+@[^@\s.]+(?:\.[^@\s.]+)+$/;
const USUAL_USN = /^\d[A-Z]{2}(\d\d)[A-Z]{2,3}(\d{3})$/;
const LATERAL_FROM = 400;

function checkUsn(usn) {
  if (usn === '') return 'The USN is missing.';
  if (/^DIP/.test(usn)) return 'The USN column says DIP (diploma) instead of a USN.';
  // Letters and digits only, and not a phone number in the wrong column.
  if (!/^[A-Z0-9]+$/.test(usn) || withoutPhones(usn) !== usn) return 'The USN is not valid.';
  return null;
}

function checkEmail(email) {
  if (email === '') return 'The email is missing.';
  if (!EMAIL.test(email)) return 'The email is not valid.';
  if (/\d(?:[^\p{L}\d]*\d){9,}/u.test(email)) return 'The email contains what looks like a phone number.';
  return null;
}

const listed = (numbers) => (numbers.length === 1 ? `${numbers[0]}` : `${numbers.slice(0, -1).join(', ')} and ${numbers.at(-1)}`);

const failed = (error) => ({ error, title: null, students: [], proctors: [], proctor_suggestions: [], problems: [] });

/**
 * rows: arrays of cell values, the first one is row 1 of the sheet.
 * emailDomain: the college domain, for example "example.com".
 *
 * Returns
 *   error       a sentence if the layout is unknown (then all lists are empty), else null
 *   title       { semester, academic_year, year_of_study, branch }, null where not found
 *   students    only rows without a blocking problem
 *   proctors    { key, name, spellings, students }, where students is a number
 *   proctor_suggestions  { keys: [a, b], message }: ask, never merge silently
 *   problems    { row, blocks, message }
 */
export function readClassList(rows, { emailDomain }) {
  const domain = text(emailDomain).toLowerCase().replace(/^@/, '');
  if (domain === '') throw new Error('readClassList needs the college email domain');

  // A sparse or missing row counts as blank.
  const sheet = Array.from(rows, (row) => Array.from(row ?? []));
  const headerIndex = sheet.findIndex((row) => readHeader(row) !== null);
  if (headerIndex === -1) {
    return failed('No header row was found. It must have columns named USN, name, proctor and email.');
  }

  const problems = [];
  const problem = (row, blocks, message) => problems.push({ row, blocks, message });

  let columns = null;
  let section = null;
  let saidNoSection = false;
  const found = [];
  const above = sheet.slice(0, headerIndex);
  for (const row of above) section = readSection(row) ?? section;
  if (section === '?') section = null;

  for (let i = headerIndex; i < sheet.length; i += 1) {
    const row = sheet[i];
    const number = i + 1;

    // The header may be repeated, for example above every section.
    const header = readHeader(row);
    if (header) {
      const error = headerError(header, number);
      if (error) return failed(error);
      columns = Object.fromEntries(Object.keys(HEADERS).map((column) => [column, header.indexOf(column)]));
      continue;
    }

    const cell = (column) => (columns[column] === -1 ? '' : text(row[columns[column]]));
    const usn = cell('usn').toUpperCase();
    const email = cell('email').toLowerCase();
    // A row with only a serial number has nobody in it.
    const filled = row.some((value, at) => text(value) !== '' && (at !== columns.serial || /\p{L}/u.test(text(value))));
    const heading = readSection(row);

    if (heading && heading !== '?') {
      section = heading;
      saidNoSection = false;
      continue;
    }
    if (!filled) continue;
    if (heading === '?' && !email.includes('@') && checkUsn(usn) !== null) {
      section = null;
      saidNoSection = true;
      problem(number, true, 'This section heading was not understood. The students below it have no section.');
      continue;
    }

    const name = withoutPhones(cell('name'));
    const proctor = withoutPhones(cell('proctor'));
    found.push({ number, usn, email, name, proctor: /\p{L}/u.test(proctor) ? proctor : '', section, cutName: name !== cell('name') });
    if (section === null && !saidNoSection) {
      saidNoSection = true;
      problem(number, false, 'There is no section heading above this row. The students from here on have no section.');
    }
  }

  const rowsWith = (field, value) => found.filter((f) => f[field] === value).map((f) => f.number);
  const students = [];
  const proctors = new Map();

  for (const f of found) {
    const blocking = [];
    const usnProblem = checkUsn(f.usn);
    if (usnProblem) blocking.push(usnProblem);
    else if (rowsWith('usn', f.usn).length > 1) blocking.push(`The same USN is in rows ${listed(rowsWith('usn', f.usn))}.`);

    const emailProblem = checkEmail(f.email);
    if (emailProblem) blocking.push(emailProblem);
    else if (rowsWith('email', f.email).length > 1) blocking.push(`The same email is in rows ${listed(rowsWith('email', f.email))}.`);

    if (!/\p{L}/u.test(f.name)) blocking.push('The name is missing.');
    for (const message of blocking) problem(f.number, true, message);

    if (!emailProblem && f.email.split('@')[1] !== domain) problem(f.number, false, `The email is outside ${domain}.`);
    if (f.proctor === '') problem(f.number, false, 'No proctor is given.');
    if (f.cutName) problem(f.number, false, 'A number was removed from the name. Check the name.');
    if (blocking.length > 0) continue;

    const usual = USUAL_USN.exec(f.usn);
    if (!usual) problem(f.number, false, 'The USN does not have the usual form, so its year and number were not read.');

    const key = f.proctor === '' ? null : proctorKey(f.proctor);
    if (key !== null) {
      if (!proctors.has(key)) proctors.set(key, { key, name: f.proctor, spellings: [], students: 0 });
      const entry = proctors.get(key);
      if (!entry.spellings.includes(f.proctor)) entry.spellings.push(f.proctor);
      entry.students += 1;
    }
    const usnNumber = usual ? Number(usual[2]) : null;
    students.push({
      row: f.number,
      usn: f.usn,
      name: f.name,
      email: f.email,
      section: f.section,
      proctor: key,
      usn_year: usual ? 2000 + Number(usual[1]) : null,
      usn_number: usnNumber,
      // Not confirmed by the college: a hint for a person, not a decision.
      might_be_lateral_entry: usnNumber !== null && usnNumber >= LATERAL_FROM,
    });
  }

  const list = [...proctors.values()];
  const suggestions = list.flatMap((a, i) => list.slice(i + 1).flatMap((b) => {
    const why = closeProctors(a, b);
    return why ? [{ keys: [a.key, b.key], message: `"${a.name}" and "${b.name}" may be the same proctor. ${why}` }] : [];
  }));

  const title = readTitle(above);
  const missingTitle = [
    title.semester === null && 'semester',
    title.academic_year === null && title.year_of_study === null && 'year',
    title.branch === null && 'branch',
  ].filter(Boolean);
  if (missingTitle.length > 0) {
    problem(headerIndex + 1, false, `Not found above this header row, or not clear: ${missingTitle.join(', ')}.`);
  }

  return {
    error: null,
    title,
    students,
    proctors: list,
    proctor_suggestions: suggestions,
    problems: problems.sort((a, b) => a.row - b.row),
  };
}
