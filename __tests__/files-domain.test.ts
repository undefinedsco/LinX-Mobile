import { LinxHTTPError } from '../src/linx/errors';
import {
  MAX_EDITABLE_TEXT_BYTES,
  PodFileError,
  appendFileName,
  classifyFileContent,
  isEditableContent,
  fileNameFromUrl,
  isHiddenCompanion,
  isUrlWithinPod,
  isValidFileName,
  mapPodFileError,
  sortPodFileEntries,
  validateFileName,
} from '../src/linx/files/domain';
import type { FilesSort, PodFileEntry } from '../src/linx/files/domain';

const podRoot = 'https://pod.example/alice/';

describe('Files domain URL and name safety', () => {
  test('accepts only same-origin resources below the Pod root', () => {
    expect(isUrlWithinPod(podRoot, podRoot)).toBe(true);
    expect(
      isUrlWithinPod('https://pod.example/alice/Documents/report.md', podRoot),
    ).toBe(true);
    expect(
      isUrlWithinPod('https://pod.example:443/alice/report.md', podRoot),
    ).toBe(true);

    expect(
      isUrlWithinPod('https://pod.example/alice-elsewhere/report.md', podRoot),
    ).toBe(false);
    expect(
      isUrlWithinPod('https://evil.example/alice/report.md', podRoot),
    ).toBe(false);
    expect(
      isUrlWithinPod('https://user@pod.example/alice/report.md', podRoot),
    ).toBe(false);
    expect(
      isUrlWithinPod(
        'https://pod.example/alice/report.md',
        'https://pod.example/alice/?view=private',
      ),
    ).toBe(false);
    expect(
      isUrlWithinPod('https://pod.example/alice/report.md#secret', podRoot),
    ).toBe(false);
  });

  test.each([
    'https://pod.example/alice/a/../report.md',
    'https://pod.example/alice/%2e%2e/report.md',
    'https://pod.example/alice/%252e%252e/report.md',
    'https://pod.example/alice/a%2f..%2freport.md',
    'https://pod.example/alice/a%5c..%5creport.md',
  ])('rejects raw and encoded traversal: %s', candidate => {
    expect(isUrlWithinPod(candidate, podRoot)).toBe(false);
  });

  test('validates and safely appends a single resource name', () => {
    expect(validateFileName('  meeting notes.md  ')).toBe('meeting notes.md');
    expect(appendFileName(podRoot, 'meeting notes.md', false)).toBe(
      'https://pod.example/alice/meeting%20notes.md',
    );
    expect(appendFileName(podRoot, 'Projects', true)).toBe(
      'https://pod.example/alice/Projects/',
    );
    expect(fileNameFromUrl(`${podRoot}100%2520literal.txt`)).toBe(
      '100%20literal.txt',
    );

    for (const invalid of [
      '',
      '.',
      '..',
      '.meta',
      'REPORT.md.ACL',
      'private.acr',
      '%2emeta',
      '../secret',
      'folder/file',
      'folder\\file',
      '%2e%2e',
      '%252e%252e',
      'line\nbreak',
      'nul\0name',
    ]) {
      expect(isValidFileName(invalid)).toBe(false);
    }
    expect(() => validateFileName('../secret')).toThrow(
      expect.objectContaining({ code: 'invalidName' }),
    );
  });

  test('hides companion resources without assigning them semantics', () => {
    expect(isHiddenCompanion('.meta')).toBe(true);
    expect(isHiddenCompanion('report.md.meta')).toBe(true);
    expect(isHiddenCompanion('https://pod.example/alice/report.md.acl')).toBe(
      true,
    );
    expect(isHiddenCompanion('https://pod.example/alice/folder/.acr')).toBe(
      true,
    );
    expect(isHiddenCompanion('metadata.md')).toBe(false);
  });
});

describe('Files domain content and sorting', () => {
  test('classifies editable text and read-only RDF independently of MIME parameters', () => {
    expect(
      classifyFileContent({
        url: `${podRoot}README.md`,
        mimeType: 'application/octet-stream',
      }),
    ).toBe('markdown');
    expect(
      classifyFileContent({
        url: `${podRoot}data`,
        mimeType: 'application/json; charset=utf-8',
      }),
    ).toBe('json');
    expect(
      classifyFileContent({
        url: `${podRoot}graph.jsonld`,
        mimeType: 'application/json',
      }),
    ).toBe('rdf');
    expect(
      classifyFileContent({
        url: `${podRoot}graph.json`,
        mimeType: 'application/ld+json',
      }),
    ).toBe('rdf');
    expect(
      classifyFileContent({
        url: `${podRoot}graph`,
        mimeType: 'text/turtle',
      }),
    ).toBe('rdf');
    expect(
      classifyFileContent({
        url: `${podRoot}picture`,
        mimeType: 'image/png',
      }),
    ).toBe('image');
    expect(
      classifyFileContent({
        url: `${podRoot}picture.png`,
        mimeType: 'text/plain',
      }),
    ).toBe('image');
  });

  test('allows plain, Markdown and JSON editing only through 5 MiB', () => {
    expect(
      isEditableContent({
        url: `${podRoot}notes.txt`,
        byteCount: MAX_EDITABLE_TEXT_BYTES,
      }),
    ).toBe(true);
    expect(
      isEditableContent({
        url: `${podRoot}notes.txt`,
        byteCount: MAX_EDITABLE_TEXT_BYTES + 1,
      }),
    ).toBe(false);
    expect(
      isEditableContent({
        url: `${podRoot}graph.ttl`,
        mimeType: 'text/turtle',
        byteCount: 10,
      }),
    ).toBe(false);
  });

  test('keeps folders first and preserves input order for equal values', () => {
    const entries: PodFileEntry[] = [
      entry('second.txt', 'resource', 10),
      entry('Zulu', 'container'),
      entry('first.txt', 'resource', 10),
      entry('Alpha', 'container'),
    ];
    const sort: FilesSort = { field: 'size', direction: 'descending' };

    expect(sortPodFileEntries(entries, sort).map(item => item.name)).toEqual([
      'Zulu',
      'Alpha',
      'second.txt',
      'first.txt',
    ]);
  });

  test('supports name, type, size and modified-time projections', () => {
    const entries: PodFileEntry[] = [
      {
        ...entry('report.pdf'),
        metadata: {
          mimeType: 'application/pdf',
          byteCount: 30,
          modifiedAt: new Date('2024-01-03T00:00:00Z'),
        },
      },
      {
        ...entry('notes.md'),
        metadata: {
          mimeType: 'text/markdown',
          byteCount: 10,
          modifiedAt: new Date('2024-01-01T00:00:00Z'),
        },
      },
    ];

    expect(
      sortPodFileEntries(entries, {
        field: 'name',
        direction: 'ascending',
      }).map(item => item.name),
    ).toEqual(['notes.md', 'report.pdf']);
    expect(
      sortPodFileEntries(entries, {
        field: 'type',
        direction: 'ascending',
      }).map(item => item.name),
    ).toEqual(['notes.md', 'report.pdf']);
    expect(
      sortPodFileEntries(entries, {
        field: 'size',
        direction: 'ascending',
      }).map(item => item.name),
    ).toEqual(['notes.md', 'report.pdf']);
    expect(
      sortPodFileEntries(entries, {
        field: 'modifiedAt',
        direction: 'descending',
      }).map(item => item.name),
    ).toEqual(['report.pdf', 'notes.md']);
  });
});

describe('Files domain errors', () => {
  test.each([
    [401, 'unauthorized'],
    [403, 'forbidden'],
    [404, 'missing'],
    [409, 'conflict'],
    [412, 'conflict'],
    [500, 'http'],
  ] as const)('maps HTTP %i to %s', (status, code) => {
    expect(
      mapPodFileError(new LinxHTTPError('request failed', status, '')).code,
    ).toBe(code);
  });

  test('preserves Pod file errors and recognizes cancellation and timeout', () => {
    const existing = new PodFileError('invalidName');
    expect(mapPodFileError(existing)).toBe(existing);

    const aborted = new Error('aborted');
    aborted.name = 'AbortError';
    expect(mapPodFileError(aborted).code).toBe('cancelled');
    expect(
      mapPodFileError(Object.assign(new Error('cancelled'), {code: 'E_CANCELLED'}))
        .code,
    ).toBe('cancelled');
    expect(
      mapPodFileError(Object.assign(new Error('timed out'), {code: 'E_TIMEOUT'}))
        .code,
    ).toBe('timeout');
    expect(
      mapPodFileError(
        Object.assign(new Error('invalid transfer'), {code: 'E_VALIDATION'}),
      ).code,
    ).toBe('validation');
    expect(mapPodFileError(new Error('request timed out')).code).toBe(
      'timeout',
    );
    expect(mapPodFileError(new TypeError('Network request failed')).code).toBe(
      'offline',
    );
  });
});

function entry(
  name: string,
  kind: PodFileEntry['kind'] = 'resource',
  byteCount?: number,
): PodFileEntry {
  const url = `${podRoot}${encodeURIComponent(name)}${
    kind === 'container' ? '/' : ''
  }`;
  return {
    id: url,
    url,
    name,
    kind,
    metadata: byteCount === undefined ? undefined : { byteCount },
  };
}
