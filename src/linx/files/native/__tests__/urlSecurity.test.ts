import {assertPodScopedUrl} from '../urlSecurity';

describe('assertPodScopedUrl', () => {
  const root = 'https://pod.example.test/alice/';

  it('accepts resources under the Pod root', () => {
    expect(() =>
      assertPodScopedUrl(
        'https://pod.example.test/alice/docs/report.md',
        root,
      ),
    ).not.toThrow();
  });

  it.each([
    'https://pod.example.test/bob/report.md',
    'https://evil.example.test/alice/report.md',
    'https://pod.example.test/alice/../bob/report.md',
    'https://pod.example.test/alice/folder/../report.md',
    'https://pod.example.test/alice/folder\\report.md',
    'https://pod.example.test/alice/%2e%2e/bob/report.md',
    'https://pod.example.test/alice/%252e%252e/bob/report.md',
    'https://pod.example.test/alice/report.md#token',
    'https://user@pod.example.test/alice/report.md',
  ])('rejects an unsafe target: %s', target => {
    expect(() => assertPodScopedUrl(target, root)).toThrow();
  });

  it('normalizes default ports when comparing origins', () => {
    expect(() =>
      assertPodScopedUrl(
        'https://pod.example.test:443/alice/report.md',
        root,
      ),
    ).not.toThrow();
  });

  it('rejects a queried Pod root', () => {
    expect(() =>
      assertPodScopedUrl(
        'https://pod.example.test/alice/report.md',
        `${root}?view=private`,
      ),
    ).toThrow('root query');
  });
});
