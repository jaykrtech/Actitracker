import { describe, it, expect } from 'vitest';
import { buildFilePath } from './filePath';

const USER = '11111111-2222-3333-4444-555555555555';
const UUID = '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}';

function parse(path) {
  const m = path.match(new RegExp(`^${USER}/(${UUID})-(.+)$`));
  expect(m, `unexpected path shape: ${path}`).not.toBeNull();
  return m[2];
}

describe('buildFilePath', () => {
  it('keeps a normal name and extension', () => {
    expect(parse(buildFilePath(USER, 'certificate.pdf'))).toBe('certificate.pdf');
  });

  it('replaces spaces', () => {
    expect(parse(buildFilePath(USER, 'my cert final.jpg'))).toBe('my_cert_final.jpg');
  });

  it('strips directory traversal', () => {
    const name = parse(buildFilePath(USER, '../../x.pdf'));
    expect(name).toBe('x.pdf');
    expect(buildFilePath(USER, '../../x.pdf')).not.toContain('..');
  });

  it('strips forward and back slashes', () => {
    const path = buildFilePath(USER, 'a/b\\c.png');
    expect(parse(path)).toBe('c.png');
    expect(path.slice(USER.length + 1)).not.toMatch(/[\\/]/);
  });

  it('replaces unicode characters and keeps the extension', () => {
    const name = parse(buildFilePath(USER, 'résumé 证书.PNG'));
    expect(name).toMatch(/^[A-Za-z0-9._-]+$/);
    expect(name.endsWith('.png')).toBe(true);
  });

  it('falls back to a default stem when nothing safe remains', () => {
    expect(parse(buildFilePath(USER, '证书.pdf'))).toBe('file.pdf');
  });

  it('handles a name with no extension', () => {
    expect(parse(buildFilePath(USER, 'scan'))).toBe('scan');
  });

  it('generates a different path each call', () => {
    expect(buildFilePath(USER, 'a.pdf')).not.toBe(buildFilePath(USER, 'a.pdf'));
  });
});
