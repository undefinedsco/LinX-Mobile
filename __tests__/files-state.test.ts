import React from 'react';
import ReactTestRenderer from 'react-test-renderer';
import type { LinxAuthSession } from '../src/linx/types';
import type { PodFileRepositoryProviding } from '../src/linx/files/data';
import type {
  PodFileEntry,
  PodFileMetadata,
  TransferProgress,
  UploadCandidate,
} from '../src/linx/files/domain';
import { PodFileError } from '../src/linx/files/domain';
import {
  useFilesExperience,
  type FilesExperienceState,
  type UseFilesExperienceOptions,
} from '../src/linx/files/state';

const ROOT = 'https://pod.example/alice/';
const FOLDER: PodFileEntry = {
  id: `${ROOT}docs/`,
  url: `${ROOT}docs/`,
  name: 'docs',
  kind: 'container',
};
const FILE: PodFileEntry = {
  id: `${ROOT}notes.md`,
  url: `${ROOT}notes.md`,
  name: 'notes.md',
  kind: 'resource',
};
const SESSION: LinxAuthSession = {
  issuerUrl: 'https://id.example/',
  clientId: 'mobile',
  webId: 'https://pod.example/alice/profile/card#me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessTokenExpirationDate: '2099-01-01T00:00:00.000Z',
};

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((resolvePromise, rejectPromise) => {
    resolve = resolvePromise;
    reject = rejectPromise;
  });
  return { promise, resolve, reject };
}

function makeRepository(
  overrides: Partial<PodFileRepositoryProviding> = {},
): PodFileRepositoryProviding {
  return {
    podRootUrl: ROOT,
    listChildren: jest.fn().mockResolvedValue([]),
    readMetadata: jest.fn().mockResolvedValue({}),
    readText: jest.fn().mockRejectedValue(new Error('not configured')),
    downloadToCache: jest.fn().mockRejectedValue(new Error('not configured')),
    createFile: jest.fn().mockRejectedValue(new Error('not configured')),
    createFolder: jest.fn().mockRejectedValue(new Error('not configured')),
    saveText: jest.fn().mockRejectedValue(new Error('not configured')),
    uploadFiles: jest.fn().mockRejectedValue(new Error('not configured')),
    rename: jest.fn().mockRejectedValue(new Error('not configured')),
    copy: jest.fn().mockRejectedValue(new Error('not configured')),
    move: jest.fn().mockRejectedValue(new Error('not configured')),
    delete: jest.fn().mockRejectedValue(new Error('not configured')),
    ...overrides,
  };
}

function HookHarness({
  options,
  onState,
}: {
  options: UseFilesExperienceOptions;
  onState(state: FilesExperienceState): void;
}) {
  onState(useFilesExperience(options));
  return null;
}

async function flush(): Promise<void> {
  await Promise.resolve();
  await Promise.resolve();
}

test('loads direct children and progressively enriches metadata', async () => {
  const fileMetadata = deferred<PodFileMetadata>();
  const repository = makeRepository({
    listChildren: jest.fn().mockResolvedValue([FILE, FOLDER]),
    readMetadata: jest.fn((url: string) =>
      url === FILE.url
        ? fileMetadata.promise
        : Promise.resolve({ mimeType: 'text/turtle' }),
    ),
  });
  let state!: FilesExperienceState;
  let renderer!: ReactTestRenderer.ReactTestRenderer;

  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(
      React.createElement(HookHarness, {
        options: { repository, session: SESSION, podRoot: ROOT },
        onState: (next: FilesExperienceState) => {
          state = next;
        },
      }),
    );
    await flush();
  });

  expect(state.loadState).toBe('loaded');
  expect(state.visibleEntries.map(entry => entry.name)).toEqual([
    'docs',
    'notes.md',
  ]);
  expect(state.isEnrichingMetadata).toBe(true);

  await ReactTestRenderer.act(async () => {
    fileMetadata.resolve({
      mimeType: 'text/markdown',
      byteCount: 42,
      modifiedAt: new Date('2026-01-02T03:04:05.000Z'),
      etag: '"one"',
    });
    await flush();
  });

  expect(state.isEnrichingMetadata).toBe(false);
  expect(state.entryForUrl(FILE.url)?.metadata?.byteCount).toBe(42);
  expect(repository.readMetadata).toHaveBeenCalledTimes(2);

  await ReactTestRenderer.act(async () => renderer.unmount());
});

test('ignores a stale folder response after navigation', async () => {
  const rootLoad = deferred<PodFileEntry[]>();
  const childLoad = deferred<PodFileEntry[]>();
  const childFile: PodFileEntry = {
    id: `${FOLDER.url}child.txt`,
    url: `${FOLDER.url}child.txt`,
    name: 'child.txt',
    kind: 'resource',
  };
  const repository = makeRepository({
    listChildren: jest.fn((url: string) =>
      url === ROOT ? rootLoad.promise : childLoad.promise,
    ),
    readMetadata: jest.fn().mockResolvedValue({}),
  });
  let state!: FilesExperienceState;
  let renderer!: ReactTestRenderer.ReactTestRenderer;

  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(
      React.createElement(HookHarness, {
        options: { repository, session: SESSION, podRoot: ROOT },
        onState: (next: FilesExperienceState) => {
          state = next;
        },
      }),
    );
    await flush();
  });

  await ReactTestRenderer.act(async () => {
    state.goToContainer(FOLDER.url);
    await flush();
    childLoad.resolve([childFile]);
    await flush();
  });
  expect(state.currentContainerUrl).toBe(FOLDER.url);
  expect(state.entries.map(entry => entry.name)).toEqual(['child.txt']);

  await ReactTestRenderer.act(async () => {
    rootLoad.resolve([FILE]);
    await flush();
  });
  expect(state.currentContainerUrl).toBe(FOLDER.url);
  expect(state.entries.map(entry => entry.name)).toEqual(['child.txt']);

  await ReactTestRenderer.act(async () => renderer.unmount());
});

test('an operation finishing after navigation refreshes only the active folder', async () => {
  const created = deferred<PodFileEntry>();
  const childFile: PodFileEntry = {
    id: `${FOLDER.url}child.txt`,
    url: `${FOLDER.url}child.txt`,
    name: 'child.txt',
    kind: 'resource',
  };
  const listChildren = jest.fn((url: string) =>
    Promise.resolve(url === ROOT ? [FOLDER] : [childFile]),
  );
  const repository = makeRepository({
    listChildren,
    readMetadata: jest.fn().mockResolvedValue({}),
    createFile: jest.fn().mockReturnValue(created.promise),
  });
  let state!: FilesExperienceState;
  let renderer!: ReactTestRenderer.ReactTestRenderer;

  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(
      React.createElement(HookHarness, {
        options: { repository, session: SESSION, podRoot: ROOT },
        onState: (next: FilesExperienceState) => {
          state = next;
        },
      }),
    );
    await flush();
  });
  expect(listChildren).toHaveBeenCalledTimes(1);

  let createPromise!: Promise<PodFileEntry>;
  await ReactTestRenderer.act(async () => {
    createPromise = state.create('text', 'created.txt');
    await flush();
  });
  await ReactTestRenderer.act(async () => {
    state.goToContainer(FOLDER.url);
    await flush();
  });
  expect(state.currentContainerUrl).toBe(FOLDER.url);
  expect(state.entries.map(entry => entry.url)).toEqual([childFile.url]);

  await ReactTestRenderer.act(async () => {
    created.resolve({
      id: `${ROOT}created.txt`,
      url: `${ROOT}created.txt`,
      name: 'created.txt',
      kind: 'resource',
    });
    await createPromise;
    await flush();
  });

  expect(
    listChildren.mock.calls.map(([url]) => url),
  ).toEqual([ROOT, FOLDER.url, FOLDER.url]);
  expect(state.currentContainerUrl).toBe(FOLDER.url);
  expect(state.entries.map(entry => entry.url)).toEqual([childFile.url]);
  expect(state.isRefreshing).toBe(false);
  expect(state.loadState).toBe('loaded');

  await ReactTestRenderer.act(async () => renderer.unmount());
});

test('resets navigation and selection when the session logs out', async () => {
  const repository = makeRepository({
    listChildren: jest.fn().mockResolvedValue([FILE, FOLDER]),
  });
  let state!: FilesExperienceState;
  let renderer!: ReactTestRenderer.ReactTestRenderer;
  const onState = (next: FilesExperienceState) => {
    state = next;
  };

  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(
      React.createElement(HookHarness, {
        options: { repository, session: SESSION, podRoot: ROOT },
        onState,
      }),
    );
    await flush();
  });
  await ReactTestRenderer.act(async () => {
    state.toggleSelection(FILE);
    state.goToContainer(FOLDER.url);
    await flush();
  });
  expect(state.selectedUrls.size).toBe(0);
  expect(state.currentContainerUrl).toBe(FOLDER.url);

  await ReactTestRenderer.act(async () => {
    renderer.update(
      React.createElement(HookHarness, {
        options: { repository, session: null, podRoot: null },
        onState,
      }),
    );
    await flush();
  });
  expect(state.currentContainerUrl).toBeNull();
  expect(state.entries).toEqual([]);
  expect(state.loadState).toBe('idle');

  await ReactTestRenderer.act(async () => renderer.unmount());
});

test('surfaces incremental and partial multi-file upload progress', async () => {
  const candidates: UploadCandidate[] = [
    { localUri: 'file:///one.txt', name: 'one.txt' },
    { localUri: 'file:///two.txt', name: 'two.txt' },
  ];
  const partial: TransferProgress = {
    totalCount: 2,
    completedCount: 2,
    succeededCount: 1,
    failures: [
      {
        candidate: candidates[1],
        error: Object.assign(new Error('Name already exists.'), {
          name: 'PodFileError',
          code: 'conflict' as const,
        }),
      },
    ],
  };
  const uploadFiles = jest.fn(
    async ({
      onProgress,
    }: Parameters<PodFileRepositoryProviding['uploadFiles']>[0]) => {
      onProgress?.({
        totalCount: 2,
        completedCount: 1,
        succeededCount: 1,
        failures: [],
      });
      return partial;
    },
  );
  const repository = makeRepository({ uploadFiles });
  let state!: FilesExperienceState;
  let renderer!: ReactTestRenderer.ReactTestRenderer;

  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(
      React.createElement(HookHarness, {
        options: { repository, session: SESSION, podRoot: ROOT },
        onState: (next: FilesExperienceState) => {
          state = next;
        },
      }),
    );
    await flush();
  });

  await ReactTestRenderer.act(async () => {
    await state.upload(candidates);
  });

  expect(state.uploadProgress).toEqual(partial);
  expect(state.statusMessage).toBe(
    'Uploaded 1 of 2 files.\ntwo.txt: Name already exists.',
  );
  expect(uploadFiles).toHaveBeenCalledWith(
    expect.objectContaining({
      containerUrl: ROOT,
      candidates,
      signal: expect.any(AbortSignal),
      onProgress: expect.any(Function),
    }),
  );

  await ReactTestRenderer.act(async () => renderer.unmount());
});

test('notifies the app when an authenticated file read expires', async () => {
  const onAuthExpired = jest.fn().mockResolvedValue(undefined);
  const repository = makeRepository({
    readText: jest
      .fn()
      .mockRejectedValue(new PodFileError('unauthorized')),
  });
  let state!: FilesExperienceState;
  let renderer!: ReactTestRenderer.ReactTestRenderer;

  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(
      React.createElement(HookHarness, {
        options: {
          repository,
          session: SESSION,
          podRoot: ROOT,
          onAuthExpired,
        },
        onState: (next: FilesExperienceState) => {
          state = next;
        },
      }),
    );
    await flush();
  });

  await ReactTestRenderer.act(async () => {
    await expect(state.readText(FILE)).rejects.toMatchObject({
      code: 'unauthorized',
    });
  });
  expect(onAuthExpired).toHaveBeenCalledTimes(1);
  expect(state.errorMessage).toBe(
    'Your Pod session has expired. Please sign in again.',
  );

  await ReactTestRenderer.act(async () => renderer.unmount());
});

test('ends the shared session when a batch upload receives a terminal 401', async () => {
  const onAuthExpired = jest.fn().mockResolvedValue(undefined);
  const repository = makeRepository({
    uploadFiles: jest
      .fn()
      .mockRejectedValue(new PodFileError('unauthorized')),
  });
  let state!: FilesExperienceState;
  let renderer!: ReactTestRenderer.ReactTestRenderer;

  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(
      React.createElement(HookHarness, {
        options: {
          repository,
          session: SESSION,
          podRoot: ROOT,
          onAuthExpired,
        },
        onState: (next: FilesExperienceState) => {
          state = next;
        },
      }),
    );
    await flush();
  });

  await ReactTestRenderer.act(async () => {
    await expect(
      state.upload([
        {
          localUri: 'file:///picked/expired.txt',
          name: 'expired.txt',
        },
      ]),
    ).rejects.toMatchObject({ code: 'unauthorized' });
  });

  expect(onAuthExpired).toHaveBeenCalledTimes(1);
  await ReactTestRenderer.act(async () => renderer.unmount());
});
