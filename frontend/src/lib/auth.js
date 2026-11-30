const COLLEGE_EMAIL = /^[^@]+@bmsce\.ac\.in$/i;

export function isCollegeEmail(email) {
  return typeof email === 'string' && COLLEGE_EMAIL.test(email);
}
