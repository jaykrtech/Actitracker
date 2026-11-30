import { describe, it, expect } from 'vitest';
import { isCollegeEmail } from './auth';

describe('isCollegeEmail', () => {
  it('accepts a valid lowercase college email', () => {
    expect(isCollegeEmail('student@bmsce.ac.in')).toBe(true);
  });
  it('accepts a valid uppercase college email', () => {
    expect(isCollegeEmail('STUDENT@BMSCE.AC.IN')).toBe(true);
  });
  it('rejects gmail.com', () => {
    expect(isCollegeEmail('student@gmail.com')).toBe(false);
  });
  it('rejects multiple @ signs', () => {
    expect(isCollegeEmail('a@b@bmsce.ac.in')).toBe(false);
  });
  it('rejects subdomain spoof', () => {
    expect(isCollegeEmail('x@evil.bmsce.ac.in')).toBe(false);
  });
  it('rejects suffix spoof', () => {
    expect(isCollegeEmail('x@bmsce.ac.in.evil.com')).toBe(false);
    expect(isCollegeEmail('bmsce.ac.in.evil.com')).toBe(false);
  });
  it('rejects empty string', () => {
    expect(isCollegeEmail('')).toBe(false);
  });
  it('rejects null', () => {
    expect(isCollegeEmail(null)).toBe(false);
  });
  it('rejects undefined', () => {
    expect(isCollegeEmail(undefined)).toBe(false);
  });
});
