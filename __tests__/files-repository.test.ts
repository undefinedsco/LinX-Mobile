import { MAX_EDITABLE_TEXT_BYTES } from '../src/linx/files/domain';
import type {
  PodFileEntry,
  TransferProgress,
  UploadCandidate,
} from '../src/linx/files/domain';
import { PodFileRepository } from '../src/linx/files/data/PodFileRepository';
import type {
  FilePodRequest,
  FilePodResponse,
  FilePodTransport,
  PodFileDownloadRequest,
  PodFileDownloadResult,
  PodFileTransfer,
  PodFileTransferProgressEvent,
  PodFileUploadRequest,
  PodFileUploadResult,
} from '../src/linx/files/data/transport';

const podRoot = 'https://pod.example/alice/';

describe('PodFileRepository list and metadata', () => {
  test('lists direct children through xpod SPARQL and filters hidden, duplicate, nested and external rows', async () => {
    const transport = new ScriptedTransport([
      response(200, {
        body: JSON.stringify({
          results: {
            bindings: [
              resource(`${podRoot}report.txt`),
              resource(`${podRoot}Documents/`),
              resource(`${podRoot}report.txt.meta`),
              resource(`${podRoot}report.txt`),
              resource(`${podRoot}nested/deep.txt`),
              resource('https://evil.example/stolen.txt'),
            ],
          },
        }),
      }),
    ]);
    const repository = makeRepository(transport);

    const entries = await repository.listChildren(podRoot);

    expect(entries.map(entry => entry.url)).toEqual([
      `${podRoot}Documents/`,
      `${podRoot}report.txt`,
    ]);
    expect(transport.requests[0]).toMatchObject({
      url: `${podRoot}-/sparql`,
      method: 'POST',
      headers: {
        Accept: 'application/sparql-results+json',
        'Content-Type': 'application/sparql-query',
      },
    });
    expect(transport.requests[0].body).toContain(
      `<${podRoot}> <http://www.w3.org/ns/ldp#contains> ?resource`,
    );
  });

  test.each([404, 405, 501])(
    'maps unavailable list endpoint HTTP %i to unsupportedProvider',
    async status => {
      const repository = makeRepository(
        new ScriptedTransport([response(status)]),
      );
      await expect(repository.listChildren(podRoot)).rejects.toMatchObject({
        code: 'unsupportedProvider',
      });
    },
  );

  test('maps malformed SPARQL JSON to unsupportedProvider', async () => {
    const repository = makeRepository(
      new ScriptedTransport([response(200, { body: 'not-json' })]),
    );
    await expect(repository.listChildren(podRoot)).rejects.toMatchObject({
      code: 'unsupportedProvider',
    });
  });

  test('reads case-insensitive HEAD metadata', async () => {
    const repository = makeRepository(
      new ScriptedTransport([
        response(200, {
          headers: {
            'content-type': 'text/plain; charset=utf-8',
            'CONTENT-LENGTH': '42',
            'last-modified': 'Wed, 03 Jan 2024 00:00:00 GMT',
            etag: '"v1"',
          },
        }),
      ]),
    );

    await expect(
      repository.readMetadata(`${podRoot}notes.txt`),
    ).resolves.toEqual({
      mimeType: 'text/plain',
      byteCount: 42,
      modifiedAt: new Date('2024-01-03T00:00:00.000Z'),
      etag: '"v1"',
    });
  });
});

describe('PodFileRepository text and creation', () => {
  test('reads JSON as editable and RDF as read-only', async () => {
    const jsonRepository = makeRepository(
      new ScriptedTransport([
        response(200, {
          headers: {
            'Content-Type': 'application/json',
            'Content-Length': '7',
            ETag: '"j1"',
          },
        }),
        response(200, {
          body: '{"a":1}',
          headers: { 'Content-Type': 'application/json', ETag: '"j1"' },
        }),
      ]),
    );
    await expect(
      jsonRepository.readText(`${podRoot}data.json`),
    ).resolves.toMatchObject({
      content: '{"a":1}',
      mimeType: 'application/json',
      etag: '"j1"',
      byteCount: 7,
      readOnly: false,
    });

    const rdfRepository = makeRepository(
      new ScriptedTransport([
        response(200, {
          headers: { 'Content-Type': 'text/turtle', ETag: '"r1"' },
        }),
        response(200, {
          body: '<> a <urn:Type> .',
          headers: { 'Content-Type': 'text/turtle', ETag: '"r1"' },
        }),
      ]),
    );
    await expect(
      rdfRepository.readText(`${podRoot}graph.ttl`),
    ).resolves.toMatchObject({ readOnly: true });
  });

  test('keeps text without an ETag read-only', async () => {
    const repository = makeRepository(
      new ScriptedTransport([
        response(200, {
          headers: {
            'Content-Type': 'text/plain',
            'Content-Length': '5',
          },
        }),
        response(200, {
          body: 'hello',
          headers: { 'Content-Type': 'text/plain' },
        }),
      ]),
    );

    await expect(
      repository.readText(`${podRoot}notes.txt`),
    ).resolves.toMatchObject({
      etag: '',
      readOnly: true,
    });
  });

  test('rejects invalid UTF-8 response bytes before opening the editor', async () => {
    const repository = makeRepository(
      new ScriptedTransport([
        response(200, {
          headers: {
            'Content-Type': 'text/plain',
            ETag: '"v1"',
          },
        }),
        response(200, {
          bodyBytes: new Uint8Array([0xc0, 0xaf]),
          headers: {
            'Content-Type': 'text/plain',
            ETag: '"v1"',
          },
        }),
      ]),
    );

    await expect(
      repository.readText(`${podRoot}invalid.txt`),
    ).rejects.toMatchObject({ code: 'invalidTextEncoding' });
  });

  test('always treats application/ld+json as read-only', async () => {
    const repository = makeRepository(
      new ScriptedTransport([
        response(200, {
          headers: {
            'Content-Type': 'application/ld+json; charset=utf-8',
            ETag: '"ld1"',
          },
        }),
        response(200, {
          body: '{"@id":"urn:example"}',
          headers: {
            'Content-Type': 'application/ld+json',
            ETag: '"ld1"',
          },
        }),
      ]),
    );

    const document = await repository.readText(`${podRoot}misleading.txt`);
    expect(document).toMatchObject({
      mimeType: 'application/ld+json',
      readOnly: true,
    });
    await expect(
      repository.saveText({
        document: { ...document, readOnly: false },
        contents: '{}',
      }),
    ).rejects.toMatchObject({ code: 'unsupportedOperation' });
  });

  test('rejects oversized text after HEAD without downloading it', async () => {
    const transport = new ScriptedTransport([
      response(200, {
        headers: {
          'Content-Type': 'text/plain',
          'Content-Length': String(MAX_EDITABLE_TEXT_BYTES + 1),
        },
      }),
    ]);
    const repository = makeRepository(transport);

    await expect(
      repository.readText(`${podRoot}huge.txt`),
    ).rejects.toMatchObject({ code: 'tooLarge' });
    expect(transport.requests).toHaveLength(1);
  });

  test('creates and saves JSON with conditional headers and fresh ETags', async () => {
    const transport = new ScriptedTransport([
      response(201, { headers: { ETag: '"v1"' } }),
      response(204, { headers: { ETag: '"v2"' } }),
    ]);
    const repository = makeRepository(transport);

    const created = await repository.createFile({
      containerUrl: podRoot,
      name: 'data.json',
      contents: '{"value":1}',
      mimeType: 'application/json',
    });
    const saved = await repository.saveText({
      document: {
        url: created.url,
        content: '{"value":1}',
        mimeType: 'application/json',
        etag: '"v1"',
        byteCount: 11,
        readOnly: false,
      },
      contents: '{"value":2}',
    });

    expect(transport.requests[0]).toMatchObject({
      url: `${podRoot}data.json`,
      method: 'PUT',
      headers: {
        'Content-Type': 'application/json',
        'If-None-Match': '*',
      },
      body: '{"value":1}',
    });
    expect(transport.requests[1]).toMatchObject({
      method: 'PUT',
      headers: {
        'Content-Type': 'application/json',
        'If-Match': '"v1"',
      },
      body: '{"value":2}',
    });
    expect(saved.etag).toBe('"v2"');
  });

  test('refreshes ETag with HEAD if a successful save omits it', async () => {
    const transport = new ScriptedTransport([
      response(204),
      response(200, { headers: { ETag: '"refreshed"' } }),
    ]);
    const repository = makeRepository(transport);

    const saved = await repository.saveText({
      document: textDocument(),
      contents: 'updated',
    });

    expect(transport.requests.map(request => request.method)).toEqual([
      'PUT',
      'HEAD',
    ]);
    expect(saved.etag).toBe('"refreshed"');
  });

  test('rejects invalid JSON before writing', async () => {
    const transport = new ScriptedTransport([]);
    const repository = makeRepository(transport);

    await expect(
      repository.createFile({
        containerUrl: podRoot,
        name: 'broken.json',
        contents: '{',
        mimeType: 'application/json',
      }),
    ).rejects.toMatchObject({ code: 'invalidJSON' });
    expect(transport.requests).toHaveLength(0);
  });

  test.each([
    ['renamed.txt', 'application/json'],
    ['payload.json', 'text/plain'],
  ])(
    'validates JSON when extension and MIME disagree for %s',
    async (name, mimeType) => {
      const transport = new ScriptedTransport([]);
      const repository = makeRepository(transport);

      await expect(
        repository.saveText({
          document: {
            ...textDocument(),
            url: `${podRoot}${name}`,
            mimeType,
          },
          contents: '{',
        }),
      ).rejects.toMatchObject({ code: 'invalidJSON' });
      expect(transport.requests).toHaveLength(0);
    },
  );

  test('rejects hidden companion names before create, upload, or rename', async () => {
    const transport = new ScriptedTransport([]);
    const transfer = new FakeTransfer();
    const repository = makeRepository(transport, transfer);

    await expect(
      repository.createFile({
        containerUrl: podRoot,
        name: 'report.txt.meta',
        contents: 'hidden',
        mimeType: 'text/plain',
      }),
    ).rejects.toMatchObject({ code: 'invalidName' });
    await expect(
      repository.createFolder({
        containerUrl: podRoot,
        name: '.acl',
      }),
    ).rejects.toMatchObject({ code: 'invalidName' });
    await expect(
      repository.rename({
        entry: fileEntry('report.txt'),
        name: 'REPORT.txt.ACR',
      }),
    ).rejects.toMatchObject({ code: 'invalidName' });

    const uploadProgress = await repository.uploadFiles({
      containerUrl: podRoot,
      candidates: [upload('.meta')],
    });
    expect(uploadProgress.failures).toEqual([
      expect.objectContaining({
        candidate: expect.objectContaining({ name: '.meta' }),
        error: expect.objectContaining({ code: 'invalidName' }),
      }),
    ]);
    expect(transport.requests).toHaveLength(0);
    expect(transfer.uploadRequests).toHaveLength(0);
  });

  test('falls back from MKCOL to an LDP BasicContainer POST', async () => {
    const transport = new ScriptedTransport([
      response(405),
      response(201, { headers: { Location: 'Projects/' } }),
    ]);
    const repository = makeRepository(transport);

    await expect(
      repository.createFolder({ containerUrl: podRoot, name: 'Projects' }),
    ).resolves.toMatchObject({
      url: `${podRoot}Projects/`,
      kind: 'container',
    });
    expect(transport.requests).toEqual([
      expect.objectContaining({
        url: `${podRoot}Projects/`,
        method: 'MKCOL',
        headers: { 'If-None-Match': '*' },
      }),
      expect.objectContaining({
        url: podRoot,
        method: 'POST',
        headers: {
          'Content-Type': 'text/turtle',
          Link: '<http://www.w3.org/ns/ldp#BasicContainer>; rel="type"',
          Slug: 'Projects',
        },
      }),
    ]);
  });
});

describe('PodFileRepository uploads, downloads and transfers', () => {
  test('uploads at most three files concurrently and reports partial success', async () => {
    const transfer = new FakeTransfer();
    let active = 0;
    let maximumActive = 0;
    transfer.uploadImplementation = async request => {
      active += 1;
      maximumActive = Math.max(maximumActive, active);
      transfer.emitProgress({
        requestId: request.requestId,
        transferredBytes: 5,
        totalBytes: 10,
      });
      await new Promise<void>(resolve => setTimeout(() => resolve(), 2));
      transfer.emitProgress({
        requestId: request.requestId,
        transferredBytes: 10,
        totalBytes: 10,
      });
      active -= 1;
      return request.candidate.name === 'conflict.txt'
        ? response(409)
        : response(201, { headers: { ETag: `"${request.candidate.name}"` } });
    };
    const repository = makeRepository(new ScriptedTransport([]), transfer);
    const candidates = [
      upload('one.txt'),
      upload('two.txt'),
      upload('conflict.txt'),
      upload('four.txt'),
      upload('five.txt'),
    ];
    const snapshots: number[] = [];

    const progress = await repository.uploadFiles({
      containerUrl: podRoot,
      candidates,
      onProgress: value => snapshots.push(value.completedCount),
    });

    expect(maximumActive).toBe(3);
    expect(progress).toMatchObject({
      totalCount: 5,
      completedCount: 5,
      succeededCount: 4,
      transferredBytes: 50,
      totalBytes: 50,
    });
    expect(progress.failures).toHaveLength(1);
    expect(progress.failures[0]).toMatchObject({
      candidate: { name: 'conflict.txt' },
      error: { code: 'conflict' },
    });
    expect(snapshots[0]).toBe(0);
    expect(snapshots.at(-1)).toBe(5);
    for (const request of transfer.uploadRequests) {
      expect(request.headers).toMatchObject({
        'If-None-Match': '*',
      });
    }
  });

  test('aggregates native byte progress for a large single-file upload', async () => {
    const transfer = new FakeTransfer();
    const totalBytes = 8 * 1024 * 1024;
    const halfway = totalBytes / 2;
    transfer.uploadImplementation = async request => {
      transfer.emitProgress({
        requestId: request.requestId,
        transferredBytes: halfway,
        totalBytes,
      });
      await Promise.resolve();
      transfer.emitProgress({
        requestId: request.requestId,
        transferredBytes: totalBytes,
        totalBytes,
      });
      return response(201);
    };
    const repository = makeRepository(new ScriptedTransport([]), transfer);
    const snapshots: TransferProgress[] = [];

    const progress = await repository.uploadFiles({
      containerUrl: podRoot,
      candidates: [
        {
          localUri: 'file:///picked/video.bin',
          name: 'video.bin',
          mimeType: 'application/octet-stream',
          byteCount: totalBytes,
        },
      ],
      onProgress: value => snapshots.push(value),
    });

    expect(snapshots).toEqual(
      expect.arrayContaining([
        expect.objectContaining({
          transferredBytes: halfway,
          totalBytes,
        }),
        expect.objectContaining({
          transferredBytes: totalBytes,
          totalBytes,
        }),
      ]),
    );
    expect(progress).toMatchObject({
      completedCount: 1,
      succeededCount: 1,
      transferredBytes: totalBytes,
      totalBytes,
    });
  });

  test('creates nested containers once for a directory upload', async () => {
    const transport = new ScriptedTransport([
      response(404),
      response(201),
      response(404),
      response(201),
    ]);
    const transfer = new FakeTransfer();
    transfer.uploadResults.push(response(201), response(201));
    const repository = makeRepository(transport, transfer);

    const progress = await repository.uploadFiles({
      containerUrl: podRoot,
      candidates: [
        {
          ...upload('one.txt'),
          relativePath: 'Imported Folder/Nested/one.txt',
        },
        {
          ...upload('two.txt'),
          relativePath: 'Imported Folder/Nested/two.txt',
        },
      ],
    });

    expect(progress).toMatchObject({ completedCount: 2, succeededCount: 2 });
    expect(transport.requests).toEqual([
      expect.objectContaining({
        url: `${podRoot}Imported%20Folder/`,
        method: 'HEAD',
      }),
      expect.objectContaining({
        url: `${podRoot}Imported%20Folder/`,
        method: 'MKCOL',
      }),
      expect.objectContaining({
        url: `${podRoot}Imported%20Folder/Nested/`,
        method: 'HEAD',
      }),
      expect.objectContaining({
        url: `${podRoot}Imported%20Folder/Nested/`,
        method: 'MKCOL',
      }),
    ]);
    expect(transfer.uploadRequests.map(request => request.url).sort()).toEqual([
      `${podRoot}Imported%20Folder/Nested/one.txt`,
      `${podRoot}Imported%20Folder/Nested/two.txt`,
    ]);
  });

  test('reports an invalid directory relative path without network I/O', async () => {
    const transport = new ScriptedTransport([]);
    const transfer = new FakeTransfer();
    const repository = makeRepository(transport, transfer);

    const progress = await repository.uploadFiles({
      containerUrl: podRoot,
      candidates: [
        {
          ...upload('secret.txt'),
          relativePath: 'Imported Folder/../secret.txt',
        },
      ],
    });

    expect(progress).toMatchObject({ completedCount: 1, succeededCount: 0 });
    expect(progress.failures).toEqual([
      expect.objectContaining({ error: expect.objectContaining({ code: 'invalidName' }) }),
    ]);
    expect(transport.requests).toHaveLength(0);
    expect(transfer.uploadRequests).toHaveLength(0);
  });

  test('aborts the batch and rethrows an unauthorized upload', async () => {
    const transfer = new FakeTransfer();
    transfer.uploadImplementation = async request => {
      if (request.candidate.name === 'unauthorized.txt') {
        return response(401);
      }
      await new Promise<void>(resolve => setTimeout(() => resolve(), 2));
      return response(201);
    };
    const repository = makeRepository(new ScriptedTransport([]), transfer);

    await expect(
      repository.uploadFiles({
        containerUrl: podRoot,
        candidates: [
          upload('unauthorized.txt'),
          upload('two.txt'),
          upload('three.txt'),
          upload('must-not-start.txt'),
        ],
      }),
    ).rejects.toMatchObject({ code: 'unauthorized' });

    expect(
      transfer.uploadRequests.some(
        request => request.candidate.name === 'must-not-start.txt',
      ),
    ).toBe(false);
    expect(transfer.cancelledIds.length).toBeGreaterThan(0);
  });

  test('removes a failed download from temporary storage', async () => {
    const transfer = new FakeTransfer();
    transfer.downloadResults.push({
      ...response(403),
      localUri: 'file:///tmp/partial.bin',
    });
    const repository = makeRepository(new ScriptedTransport([]), transfer);

    await expect(
      repository.downloadToCache(`${podRoot}private.bin`),
    ).rejects.toMatchObject({ code: 'forbidden' });
    expect(transfer.removedUris).toEqual(['file:///tmp/partial.bin']);
  });

  test('uses WebDAV COPY with a scoped Destination and no overwrite', async () => {
    const transport = new ScriptedTransport([response(201), response(404)]);
    const repository = makeRepository(transport);

    const copied = await repository.copy({
      entry: fileEntry('report.md'),
      destinationContainerUrl: `${podRoot}Archive/`,
      name: 'report copy.md',
    });

    expect(copied.url).toBe(`${podRoot}Archive/report%20copy.md`);
    expect(transport.requests[0]).toMatchObject({
      url: `${podRoot}report.md`,
      method: 'COPY',
      headers: {
        Destination: `${podRoot}Archive/report%20copy.md`,
        Overwrite: 'F',
      },
    });
  });

  test('does not recursively fall back for an unsupported container transfer', async () => {
    const transfer = new FakeTransfer();
    const repository = makeRepository(
      new ScriptedTransport([response(405)]),
      transfer,
    );

    await expect(
      repository.copy({
        entry: folderEntry('Projects'),
        destinationContainerUrl: `${podRoot}Archive/`,
      }),
    ).rejects.toMatchObject({ code: 'unsupportedOperation' });
    expect(transfer.downloadRequests).toHaveLength(0);
  });

  test('falls back to streamed download and conditional upload for a regular file', async () => {
    const transport = new ScriptedTransport([response(501), response(404)]);
    const transfer = new FakeTransfer();
    transfer.downloadResults.push({
      ...response(200, {
        headers: { 'Content-Type': 'text/markdown', ETag: '"source"' },
      }),
      localUri: 'file:///tmp/report.md',
    });
    transfer.uploadResults.push(response(201, { headers: { ETag: '"copy"' } }));
    const repository = makeRepository(transport, transfer);

    const copied = await repository.copy({
      entry: fileEntry('report.md'),
      destinationContainerUrl: `${podRoot}Archive/`,
    });

    expect(copied.url).toBe(`${podRoot}Archive/report.md`);
    expect(transfer.uploadRequests[0]).toMatchObject({
      url: `${podRoot}Archive/report.md`,
      headers: {
        'Content-Type': 'text/markdown',
        'If-None-Match': '*',
      },
      candidate: { localUri: 'file:///tmp/report.md' },
    });
    expect(transfer.removedUris).toEqual(['file:///tmp/report.md']);
  });

  test('copies a metadata companion with owner rewrite during fallback transfer', async () => {
    const transport = new ScriptedTransport([
      response(501),
      response(200, {
        body: [
          '@prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .',
          '@prefix stat: <http://www.w3.org/ns/posix/stat#> .',
          `<${podRoot}report.md> rdfs:label "Report" ; stat:size 42 .`,
        ].join('\n'),
      }),
      response(204),
    ]);
    const transfer = new FakeTransfer();
    transfer.downloadResults.push({
      ...response(200, { headers: { 'Content-Type': 'text/markdown', ETag: '"source"' } }),
      localUri: 'file:///tmp/report.md',
    });
    transfer.uploadResults.push(response(201, { headers: { ETag: '"copy"' } }));
    const repository = makeRepository(transport, transfer);

    await repository.copy({
      entry: fileEntry('report.md'),
      destinationContainerUrl: `${podRoot}Archive/`,
    });

    expect(transport.requests[1]).toMatchObject({
      url: `${podRoot}report.md.meta`,
      method: 'GET',
    });
    expect(transport.requests[2]).toMatchObject({
      url: `${podRoot}Archive/report.md.meta`,
      method: 'PATCH',
    });
    expect(transport.requests[2].body).toContain(`<${podRoot}Archive/report.md>`);
    expect(transport.requests[2].body).not.toContain('posix/stat#size>');
  });

  test('rolls back a fallback MOVE destination when deleting the source fails', async () => {
    const source = fileEntry('report.md', '"source"');
    const transport = new ScriptedTransport([
      response(405),
      response(404),
      response(412),
      response(204),
    ]);
    const transfer = new FakeTransfer();
    transfer.downloadResults.push({
      ...response(200, {
        headers: { 'Content-Type': 'text/markdown', ETag: '"source"' },
      }),
      localUri: 'file:///tmp/report.md',
    });
    transfer.uploadResults.push(
      response(201, { headers: { ETag: '"destination"' } }),
    );
    const repository = makeRepository(transport, transfer);

    await expect(
      repository.move({
        entry: source,
        destinationContainerUrl: `${podRoot}Archive/`,
      }),
    ).rejects.toMatchObject({ code: 'conflict' });

    expect(transport.requests).toEqual([
      expect.objectContaining({ method: 'MOVE' }),
      expect.objectContaining({
        url: `${source.url}.meta`,
        method: 'GET',
      }),
      expect.objectContaining({
        url: source.url,
        method: 'DELETE',
        headers: { 'If-Match': '"source"' },
      }),
      expect.objectContaining({
        url: `${podRoot}Archive/report.md`,
        method: 'DELETE',
        headers: { 'If-Match': '"destination"' },
      }),
    ]);
  });

  test('reads an ETag before permanent delete and rejects out-of-Pod destinations', async () => {
    const transport = new ScriptedTransport([
      response(200, { headers: { ETag: '"current"' } }),
      response(204),
      response(404),
    ]);
    const repository = makeRepository(transport);
    const entry = fileEntry('notes.txt');

    await repository.delete({ entry });
    expect(transport.requests).toEqual([
      expect.objectContaining({ url: entry.url, method: 'HEAD' }),
      expect.objectContaining({
        url: entry.url,
        method: 'DELETE',
        headers: { 'If-Match': '"current"' },
      }),
      expect.objectContaining({
        url: `${entry.url}.meta`,
        method: 'HEAD',
      }),
    ]);

    await expect(
      repository.copy({
        entry,
        destinationContainerUrl: 'https://evil.example/',
      }),
    ).rejects.toMatchObject({ code: 'outsidePod' });
    expect(transport.requests).toHaveLength(3);
  });
});

class ScriptedTransport implements FilePodTransport {
  readonly requests: FilePodRequest[] = [];

  constructor(private readonly script: Array<FilePodResponse | Error>) {}

  async send(request: FilePodRequest): Promise<FilePodResponse> {
    this.requests.push(request);
    const next = this.script.shift();
    if (next instanceof Error) {
      throw next;
    }
    if (!next) {
      throw new Error(`Unexpected ${request.method} ${request.url}`);
    }
    return next;
  }
}

class FakeTransfer implements PodFileTransfer {
  readonly downloadRequests: PodFileDownloadRequest[] = [];
  readonly uploadRequests: PodFileUploadRequest[] = [];
  readonly downloadResults: PodFileDownloadResult[] = [];
  readonly uploadResults: PodFileUploadResult[] = [];
  readonly removedUris: string[] = [];
  readonly cancelledIds: string[] = [];
  private readonly progressListeners = new Set<
    (event: PodFileTransferProgressEvent) => void
  >();
  uploadImplementation?: (
    request: PodFileUploadRequest,
  ) => Promise<PodFileUploadResult>;

  async download(
    request: PodFileDownloadRequest,
  ): Promise<PodFileDownloadResult> {
    this.downloadRequests.push(request);
    const result = this.downloadResults.shift();
    if (!result) {
      throw new Error('Unexpected download');
    }
    return result;
  }

  async upload(request: PodFileUploadRequest): Promise<PodFileUploadResult> {
    this.uploadRequests.push(request);
    if (this.uploadImplementation) {
      return this.uploadImplementation(request);
    }
    const result = this.uploadResults.shift();
    if (!result) {
      throw new Error('Unexpected upload');
    }
    return result;
  }

  async cancel(requestId: string): Promise<void> {
    this.cancelledIds.push(requestId);
  }

  async removeTemporaryFile(localUri: string): Promise<void> {
    this.removedUris.push(localUri);
  }

  async clearTemporaryFiles(): Promise<void> {}

  subscribeProgress(
    listener: (event: PodFileTransferProgressEvent) => void,
  ): () => void {
    this.progressListeners.add(listener);
    return () => {
      this.progressListeners.delete(listener);
    };
  }

  emitProgress(event: PodFileTransferProgressEvent): void {
    for (const listener of this.progressListeners) {
      listener(event);
    }
  }
}

function makeRepository(
  transport: FilePodTransport,
  transfer = new FakeTransfer(),
): PodFileRepository {
  let id = 0;
  return new PodFileRepository({
    podRootUrl: podRoot,
    transport,
    transfer,
    requestIdFactory: () => `request-${++id}`,
  });
}

function response(
  status: number,
  input: Omit<FilePodResponse, 'status'> = {},
): FilePodResponse {
  return { status, ...input };
}

function resource(value: string): Record<string, unknown> {
  return { resource: { type: 'uri', value } };
}

function upload(name: string): UploadCandidate {
  return {
    localUri: `file:///picked/${encodeURIComponent(name)}`,
    name,
    mimeType: 'text/plain',
    byteCount: 10,
  };
}

function fileEntry(name: string, etag?: string): PodFileEntry {
  const url = `${podRoot}${encodeURIComponent(name)}`;
  return {
    id: url,
    url,
    name,
    kind: 'resource',
    metadata: {
      mimeType: name.endsWith('.md') ? 'text/markdown' : 'text/plain',
      byteCount: 10,
      etag,
    },
  };
}

function folderEntry(name: string): PodFileEntry {
  const url = `${podRoot}${encodeURIComponent(name)}/`;
  return { id: url, url, name, kind: 'container' };
}

function textDocument() {
  return {
    url: `${podRoot}notes.txt`,
    content: 'before',
    mimeType: 'text/plain',
    etag: '"before"',
    byteCount: 6,
    readOnly: false,
  };
}
