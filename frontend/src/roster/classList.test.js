import { describe, expect, it } from 'vitest';
import { readClassList } from './classList.js';

const TITLE = [
  ['EXAMPLE COLLEGE OF ENGINEERING'],
  ['SEMESTER: III', null, 'ACADEMIC YEAR 2025-26'],
  ['BRANCH: Computer Science and Engineering'],
];
const HEADER = ['SL NO', 'USN', 'NAME OF THE STUDENT', 'PROCTOR', 'E-mail ID', 'PHONE NO'];

const usn = (n) => `1XX25CS${String(n).padStart(3, '0')}`;
// A valid student row; `changes` replaces cells by column.
const student = (n, changes = {}) => {
  const cells = { serial: n, usn: usn(n), name: `Student ${'ABCDEFGHIJ'[n % 10]}`, proctor: 'KRS', email: `student${n}@example.com`, phone: 9000000000 + n, ...changes };
  return [cells.serial, cells.usn, cells.name, cells.proctor, cells.email, cells.phone];
};
const read = (rows) => readClassList(rows, { emailDomain: 'example.com' });
// The title is rows 1-3, the header row 4, "SECTION A" row 5, so the first student is row 6.
const sheet = (...rows) => read([...TITLE, HEADER, ['SECTION A'], ...rows]);
const problemsOf = (result) => result.problems.map((p) => [p.row, p.blocks, p.message]);

describe('a clean sheet', () => {
  const result = read([...TITLE, HEADER, ['SECTION A'], student(1), student(2), [], ['Section - B'], student(3, { proctor: 'ABC' })]);

  it('gives the title', () => {
    expect(result.error).toBeNull();
    expect(result.title).toEqual({
      semester: 3, academic_year: '2025-26', year_of_study: null, branch: 'Computer Science and Engineering',
    });
  });

  it('gives every student with section, proctor and what the USN says', () => {
    expect(result.problems).toEqual([]);
    expect(result.students).toHaveLength(3);
    expect(result.students[0]).toEqual({
      row: 6, usn: '1XX25CS001', name: 'Student B', email: 'student1@example.com', section: 'A', proctor: 'KRS',
      usn_year: 2025, usn_number: 1, might_be_lateral_entry: false,
    });
    expect(result.students.map((s) => [s.row, s.section])).toEqual([[6, 'A'], [7, 'A'], [10, 'B']]);
  });

  it('gives the proctors', () => {
    expect(result.proctors).toEqual([
      { key: 'KRS', name: 'KRS', spellings: ['KRS'], students: 2 },
      { key: 'ABC', name: 'ABC', spellings: ['ABC'], students: 1 },
    ]);
    expect(result.proctor_suggestions).toEqual([]);
  });
});

describe('layout', () => {
  it('finds columns by name, not by position', () => {
    const result = read([...TITLE,
      ['Email', 'Remarks', 'Mobile', 'Proctor Name', 'Student Name', 'usn'], ['A'],
      ['one@example.com', 'x', '9000000001', 'KRS', 'Student One', usn(1)]]);
    expect(result.students).toMatchObject([{ usn: usn(1), name: 'Student One', email: 'one@example.com', proctor: 'KRS', section: 'A' }]);
    expect(result.problems).toEqual([]);
  });

  it('accepts a header that is repeated, also with other positions', () => {
    const result = sheet(student(1), ['SECTION B'], ['USN', 'EMAIL', 'NAME', 'PROCTOR'], [usn(2), 'two@example.com', 'Student Two', 'KRS']);
    expect(result.students.map((s) => [s.usn, s.section, s.email])).toEqual([
      [usn(1), 'A', 'student1@example.com'], [usn(2), 'B', 'two@example.com']]);
  });

  it.each([
    ['nothing', []],
    ['no header', [['some text'], student(1)]],
    ['no USN column', [['SL NO', 'ROLL', 'NAME', 'PROCTOR', 'EMAIL'], student(1)]],
  ])('gives an error for %s', (_name, rows) => {
    const result = read(rows);
    expect(result.error).toBe('No header row was found. It must have columns named USN, name, proctor and email.');
    expect([result.students, result.proctors, result.problems]).toEqual([[], [], []]);
  });

  it('names the columns that are missing or double', () => {
    expect(read([['SL NO', 'USN', 'NAME'], student(1)]).error)
      .toBe('Row 1 looks like the header, but it has no column for: proctor, email.');
    expect(read([['USN', 'NAME', 'PROCTOR', 'EMAIL', 'E-MAIL ID'], student(1)]).error)
      .toBe('Row 1 looks like the header, but more than one column could be the email.');
  });

  it('reads the title in other words, and never picks between two answers', () => {
    const title = (...rows) => read([...rows, HEADER, ['A'], student(1)]);
    expect(title(['DEPARTMENT OF PHYSICS'], ['5th SEM', '2025-2026']).title)
      .toEqual({ semester: 5, academic_year: '2025-26', year_of_study: null, branch: 'PHYSICS' });
    expect(title(['BRANCH', 'CSE', 'II YEAR', 'IV SEMESTER']).title)
      .toEqual({ semester: 4, academic_year: null, year_of_study: 2, branch: 'CSE' });
    expect(title(['YEAR: II SEM: III BRANCH: CSE']).title)
      .toEqual({ semester: 3, academic_year: null, year_of_study: 2, branch: 'CSE' });
    const unclear = title(['III SEM and V SEM', 'BRANCH: CSE', '2025-26']);
    expect(unclear.title.semester).toBeNull();
    expect(problemsOf(unclear)).toEqual([[2, false, 'Not found above this header row, or not clear: semester.']]);
    expect(problemsOf(title())).toEqual([[1, false, 'Not found above this header row, or not clear: semester, year, branch.']]);
  });

  it.each(['A', 'SECTION A', 'Section - A', "'A' SECTION", 'Sec: a', 'a section'])('reads the heading %s', (heading) => {
    expect(read([...TITLE, HEADER, [null, heading], student(1)]).students[0].section).toBe('A');
    // Merged cells may repeat the text in every cell.
    expect(read([...TITLE, HEADER, Array(6).fill(heading), student(1)]).students[0].section).toBe('A');
  });

  it('accepts V, and does not guess a section it cannot read', () => {
    const result = sheet(student(1), ['SECTION V'], student(2), ['SECTION W'], student(3));
    expect(result.students.map((s) => s.section)).toEqual(['A', 'V', null]);
    expect(problemsOf(result)).toEqual([[9, true, 'This section heading was not understood. The students below it have no section.']]);
  });

  it('takes a section from above the header, and says once when there is none', () => {
    expect(read([...TITLE, ['SECTION C'], HEADER, student(1)]).students[0].section).toBe('C');
    expect(problemsOf(read([...TITLE, HEADER, student(1), student(2)]))).toEqual([
      [5, false, 'There is no section heading above this row. The students from here on have no section.']]);
  });

  it('skips blank rows and rows with only a serial number', () => {
    const result = sheet([], [null, '', '   '], undefined, [7], student(1));
    expect(result.students.map((s) => s.row)).toEqual([10]);
    expect(result.problems).toEqual([]);
  });
});

it('reports text it does not understand, also in the first column', () => {
  const result = sheet(student(1), ['Total: 60']);
  expect(problemsOf(result)).toEqual([
    [7, true, 'The USN is missing.'], [7, true, 'The email is missing.'], [7, true, 'The name is missing.'],
    [7, false, 'No proctor is given.']]);
  expect(result.students).toHaveLength(1);
});

describe('cells', () => {
  it('trims text, lowercases emails and uppercases USNs', () => {
    const result = sheet(student(1, { usn: ' 1xx25cs001 ', name: '  Student \n One\u00a0', email: '\tStudent.One@Example.COM\u200b ', proctor: ' KRS ' }));
    expect(result.students).toMatchObject([{ usn: '1XX25CS001', name: 'Student One', email: 'student.one@example.com', proctor: 'KRS' }]);
    expect(result.problems).toEqual([]);
  });

  it('flags numbers from 400 as perhaps lateral entry, and nothing more', () => {
    const result = sheet(student(399), student(400));
    expect(result.students.map((s) => [s.usn_number, s.might_be_lateral_entry])).toEqual([[399, false], [400, true]]);
    expect(Object.keys(result.students[1]).some((key) => /entry_type|admission/.test(key))).toBe(false);
  });
});

describe('problems that block a row', () => {
  it.each([
    ['a missing USN', { usn: '' }, 'The USN is missing.'],
    ['DIP', { usn: 'DIP' }, 'The USN column says DIP (diploma) instead of a USN.'],
    ['dip in small letters', { usn: 'dip ' }, 'The USN column says DIP (diploma) instead of a USN.'],
    ['a USN with a space', { usn: '1XX25 CS001' }, 'The USN is not valid.'],
    ['a missing email', { email: null }, 'The email is missing.'],
    ['an email without @', { email: 'student.example.com' }, 'The email is not valid.'],
    ['two emails', { email: 'a@example.com, b@example.com' }, 'The email is not valid.'],
    ['a missing name', { name: ' ' }, 'The name is missing.'],
    ['a name without letters', { name: '-' }, 'The name is missing.'],
  ])('%s', (_name, changes, message) => {
    const result = sheet(student(1, changes), student(2));
    expect(problemsOf(result)).toEqual([[6, true, message]]);
    expect(result.students.map((s) => s.usn)).toEqual([usn(2)]);
  });

  it('a repeated USN blocks every row that has it', () => {
    const result = sheet(student(1), student(2), student(3, { usn: usn(1).toLowerCase() }), student(4, { usn: usn(1) }));
    expect(problemsOf(result)).toEqual([6, 8, 9].map((row) => [row, true, 'The same USN is in rows 6, 8 and 9.']));
    expect(result.students.map((s) => s.usn)).toEqual([usn(2)]);
  });

  it('a repeated email blocks every row that has it', () => {
    const result = sheet(student(1), student(2, { email: 'STUDENT1@example.com' }));
    expect(problemsOf(result)).toEqual([6, 7].map((row) => [row, true, 'The same email is in rows 6 and 7.']));
    expect(result.students).toEqual([]);
  });

  it('gives every problem of a row', () => {
    expect(problemsOf(sheet(student(1, { usn: '', name: '', email: 'x', proctor: '' })))).toEqual([
      [6, true, 'The USN is missing.'], [6, true, 'The email is not valid.'], [6, true, 'The name is missing.'],
      [6, false, 'No proctor is given.']]);
  });
});

describe('warnings that do not block', () => {
  it.each([
    ['another email domain', { email: 'one@example.org' }, 'The email is outside example.com.'],
    ['a subdomain', { email: 'one@mail.example.com' }, 'The email is outside example.com.'],
    ['no proctor', { proctor: null }, 'No proctor is given.'],
    ['a dash as proctor', { proctor: '-' }, 'No proctor is given.'],
    ['an unusual USN', { usn: 'ABC123' }, 'The USN does not have the usual form, so its year and number were not read.'],
  ])('%s', (_name, changes, message) => {
    const result = sheet(student(1, changes));
    expect(problemsOf(result)).toEqual([[6, false, message]]);
    expect(result.students).toHaveLength(1);
  });
});

describe('phone numbers', () => {
  // The same number in many forms, in every column and in the title.
  const forms = ['9876543210', 9876543210, '+91 98765 43210', '98765-43210', '(98765) 43210', '+91-9876-543-210', '９８７６５４３２１０'];
  const digitsIn = (result) => JSON.stringify(result).replace(/[^\p{L}\d]/gu, '');

  it.each(forms.map((f) => [f]))('%s never appears in the result', (phone) => {
    const result = read([
      ['BRANCH: CSE', `Contact ${phone}`], ['BRANCH: CSE', phone], ['III SEM', '2025-26', phone],
      [...HEADER, 'PARENT PHONE'], ['SECTION A'], [phone], [null, phone],
      [...student(1, { phone }), phone],
      student(2, { usn: phone }),
      student(3, { name: phone }),
      student(4, { name: `Student Four ${phone}` }),
      student(5, { email: phone }),
      student(6, { email: `${phone}@example.com` }),
      student(7, { proctor: phone }),
      student(8, { proctor: `KRT ${phone}` }),
      student(9, { serial: phone }),
      [`SECTION ${phone}`],
    ]);
    expect(result.error).toBeNull();
    expect(digitsIn(result)).not.toContain('9876543210');
    // The rest of those cells is still used.
    expect(result.title.branch).toBe('CSE');
    expect(result.students.find((s) => s.usn === usn(4)).name).toBe('Student Four');
    expect(result.students.find((s) => s.usn === usn(8)).proctor).toBe('KRT');
    expect(result.proctor_suggestions).toHaveLength(1);
  });

  it('is not in the error of an unknown layout either', () => {
    expect(digitsIn(read([['USN', 'NAME', '9876543210'], student(1)]))).not.toContain('9876543210');
  });
});

describe('proctors', () => {
  const proctors = (...names) => sheet(...names.map((proctor, i) => student(i + 1, { proctor })));

  it('treats case, dots and spaces as the same proctor', () => {
    const result = proctors('K.R.S', 'krs', 'K R S.', 'Kavya Example', 'KAVYA  EXAMPLE');
    expect(result.proctors).toEqual([
      { key: 'KRS', name: 'K.R.S', spellings: ['K.R.S', 'krs', 'K R S.'], students: 3 },
      { key: 'KAVYAEXAMPLE', name: 'Kavya Example', spellings: ['Kavya Example', 'KAVYA EXAMPLE'], students: 2 },
    ]);
    expect(result.students.map((s) => s.proctor)).toEqual(['KRS', 'KRS', 'KRS', 'KAVYAEXAMPLE', 'KAVYAEXAMPLE']);
    expect(result.proctor_suggestions).toEqual([]);
  });

  it.each([
    ['initials of a full name', 'KE', 'Kavya Example', 'One could be the initials of the other.'],
    ['partly initials', 'K. R. Example', 'Kavya R Example', 'One could be the initials of the other.'],
    ['a title', 'Dr. K R S', 'KRS', 'The names differ only in a title.'],
    ['a different letter', 'KRS', 'KRT', 'The names differ in one letter.'],
    ['a missing letter', 'Kavya Example', 'Kavya Exmple', 'The names differ in one letter.'],
    ['swapped letters', 'KRS', 'KSR', 'The names differ in one letter.'],
  ])('suggests but does not merge: %s', (_name, a, b, why) => {
    const result = proctors(a, b);
    expect(result.proctors).toHaveLength(2);
    expect(result.proctor_suggestions).toEqual([
      { keys: result.proctors.map((p) => p.key), message: `"${a}" and "${b}" may be the same proctor. ${why}` }]);
  });

  it.each([['KRS', 'ABC'], ['KR', 'KS'], ['Kavya Example', 'Kiran Sample'], ['KRS', 'Kavya Example']])(
    'does not suggest %s and %s', (a, b) => {
      expect(proctors(a, b).proctor_suggestions).toEqual([]);
    });
});

it('needs the college domain and accepts it with @ and capitals', () => {
  expect(() => readClassList([], { emailDomain: ' ' })).toThrow('college email domain');
  const result = readClassList([...TITLE, HEADER, ['A'], student(1)], { emailDomain: '@Example.com' });
  expect(result.problems).toEqual([]);
});
