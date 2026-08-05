import {
  FILES_RECENT_SCOPE,
  createDefaultStructuredViewState,
  filesFavoriteResourceUri,
  renderFilesFavoriteTurtle,
  type FilesFavoriteTarget,
} from '../src/linx/files/contract';
import {FavoriteService} from '../src/linx/files/data/FavoriteService';
import {FilesScopeService} from '../src/linx/files/data/FilesScopeService';
import {
  FilesSceneStore,
  StructuredViewStateStore,
  type KeyValueStorage,
} from '../src/linx/files/data/LocalFilesStateStore';
import type {PodFileRepositoryProviding} from '../src/linx/files/data/PodFileRepository';
import type {PodFileEntry, PodFileMetadata} from '../src/linx/files/domain';
import type {PodClient} from '../src/linx/pod/client';

const POD_ROOT = 'https://pod.example/alice/';
const WORKSPACE = `${POD_ROOT}workspaces/current/`;

function entry(url: string, kind: PodFileEntry['kind'] = 'resource'): PodFileEntry {
  return {
    id: url,
    url,
    name: decodeURIComponent(new URL(url).pathname.split('/').filter(Boolean).at(-1) ?? ''),
    kind,
  };
}

function makeRepository(overrides: Partial<PodFileRepositoryProviding> = {}): PodFileRepositoryProviding {
  return {
    podRootUrl: POD_ROOT,
    listChildren: jest.fn().mockResolvedValue([]),
    readMetadata: jest.fn().mockResolvedValue({}),
    readText: jest.fn(),
    downloadToCache: jest.fn(),
    createFile: jest.fn(),
    createFolder: jest.fn(),
    saveText: jest.fn(),
    uploadFiles: jest.fn(),
    rename: jest.fn(),
    copy: jest.fn(),
    move: jest.fn(),
    delete: jest.fn(),
    ...overrides,
  } as PodFileRepositoryProviding;
}

class MemoryStorage implements KeyValueStorage {
  readonly values = new Map<string, string>();

  async getItem(key: string): Promise<string | null> {
    return this.values.get(key) ?? null;
  }

  async setItem(key: string, value: string): Promise<void> {
    this.values.set(key, value);
  }

  async removeItem(key: string): Promise<void> {
    this.values.delete(key);
  }
}

function response(status: number): Response {
  return {
    status,
    ok: status >= 200 && status < 300,
    headers: new Headers(),
    text: jest.fn().mockResolvedValue(''),
  } as unknown as Response;
}

test('All merges only direct Pod-root and current workspace children', async () => {
  const shared = entry(`${POD_ROOT}shared.ttl`);
  const listChildren = jest.fn(async (container: string) => {
    if (container === POD_ROOT) {
      return [entry(`${POD_ROOT}Documents/`, 'container'), shared];
    }
    if (container === WORKSPACE) {
      return [shared, entry(`${WORKSPACE}board.ttl`)];
    }
    throw new Error(`unexpected container ${container}`);
  });
  const service = new FilesScopeService(makeRepository({listChildren}));

  const result = await service.load({
    locationScope: {kind: 'all'},
    workspaceContainerUri: WORKSPACE,
  });

  expect(listChildren.mock.calls.map(call => call[0])).toEqual([
    POD_ROOT,
    WORKSPACE,
  ]);
  expect(result.map(item => item.url)).toEqual([
    `${POD_ROOT}Documents/`,
    `${POD_ROOT}shared.ttl`,
    `${WORKSPACE}board.ttl`,
  ]);
});

test('Recent honors the 200-item scan and 20-item display limits', async () => {
  const resources = Array.from({length: 205}, (_, index) =>
    entry(`${POD_ROOT}file-${String(index).padStart(3, '0')}.txt`),
  );
  const readMetadata = jest.fn(async (url: string): Promise<PodFileMetadata> => {
    const index = Number(url.match(/file-(\d+)/)?.[1] ?? 0);
    return {modifiedAt: new Date(Date.UTC(2025, 0, 1, 0, 0, index))};
  });
  const service = new FilesScopeService(makeRepository({
    listChildren: jest.fn().mockResolvedValue(resources),
    readMetadata,
  }));

  const result = await service.load({locationScope: FILES_RECENT_SCOPE});

  expect(readMetadata).toHaveBeenCalledTimes(200);
  expect(result).toHaveLength(20);
  expect(result[0].url).toBe(`${POD_ROOT}file-199.txt`);
  expect(result.at(-1)?.url).toBe(`${POD_ROOT}file-180.txt`);
});

test('Chat Files accepts only explicit in-Pod artifacts plus the current workspace', async () => {
  const attachment = `${POD_ROOT}chat/photo.png`;
  const artifact = `${POD_ROOT}runtime/result.json`;
  const workspaceEntry = entry(`${WORKSPACE}notes.md`);
  const listChildren = jest.fn().mockResolvedValue([workspaceEntry]);
  const readMetadata = jest.fn().mockResolvedValue({mimeType: 'application/json'});
  const service = new FilesScopeService(makeRepository({listChildren, readMetadata}));

  const result = await service.load({
    locationScope: {kind: 'all'},
    entryScope: {
      kind: 'chat-files',
      workspaceUri: WORKSPACE,
      attachmentUris: [attachment, 'https://evil.example/stolen.txt'],
      runtimeArtifactUris: [artifact, attachment],
    },
  });

  expect(result.map(item => item.url)).toEqual([
    workspaceEntry.url,
    attachment,
    artifact,
  ]);
  expect(result[0].tags).toContain('workspace');
  expect(result[1].tags).toContain('attachment');
  expect(result[2].tags).toContain('runtime-artifact');
  expect(readMetadata).toHaveBeenCalledTimes(2);
});

test('device-local state restores legacy fileId without persisting treeNodeId', async () => {
  const storage = new MemoryStorage();
  const sceneStore = new FilesSceneStore(storage);
  const webId = 'https://id.example/alice#me';
  storage.values.set(
    `linx.files.scene.v1.${encodeURIComponent(webId)}`,
    JSON.stringify({fileId: `${POD_ROOT}Documents/report.md`, treeNodeId: 'obsolete-node'}),
  );

  const restored = await sceneStore.load(webId, POD_ROOT);

  expect(restored).toMatchObject({
    resourceUri: `${POD_ROOT}Documents/report.md`,
    containerUri: `${POD_ROOT}Documents/`,
  });
  expect(restored).not.toHaveProperty('treeNodeId');

  const viewStore = new StructuredViewStateStore(storage);
  const documentUri = `${POD_ROOT}private/people.ttl`;
  const state = createDefaultStructuredViewState(documentUri);
  state.viewMode = 'whiteboard';
  state.whiteboard.camera = {x: 42, y: -5, zoom: 1.5};
  await viewStore.save(webId, state);
  await expect(viewStore.load(webId, documentUri)).resolves.toMatchObject({
    documentUri,
    viewMode: 'whiteboard',
    whiteboard: {camera: {x: 42, y: -5, zoom: 1.5}},
  });
});

test('Favorite writes a relationship resource and deletes it with ETag CAS', async () => {
  const target = entry(`${POD_ROOT}Documents/report.md`);
  const request = jest.fn()
    .mockResolvedValueOnce(response(201))
    .mockResolvedValueOnce(response(204));
  const client = {
    head: jest.fn().mockResolvedValue(true),
    putContainer: jest.fn(),
    request,
  } as unknown as PodClient;
  const repository = makeRepository({
    readMetadata: jest.fn().mockResolvedValue({etag: '"favorite-v1"'}),
  });
  const service = new FavoriteService(repository, client);

  const favorite = await service.add(target, `${POD_ROOT}Documents/`);
  await service.remove(target.url);

  expect(favorite).toMatchObject({
    targetUri: target.url,
    title: 'report.md',
    scene: {
      resourceUri: target.url,
      containerUri: `${POD_ROOT}Documents/`,
    },
  });
  const createBody = request.mock.calls[0][1].body as string;
  expect(renderFilesFavoriteTurtle(favorite as FilesFavoriteTarget)).toBe(createBody);
  expect(request.mock.calls[0][1].headers).toMatchObject({'If-None-Match': '*'});
  expect(request.mock.calls[1][1]).toMatchObject({
    method: 'DELETE',
    headers: {'If-Match': '"favorite-v1"'},
  });
});

test('Favorite returns the persisted relationship after an idempotent create race', async () => {
  const target = entry(`${POD_ROOT}Documents/report.md`);
  const resourceUri = filesFavoriteResourceUri(POD_ROOT, target.url);
  const persisted: FilesFavoriteTarget = {
    contractVersion: 1,
    id: `${resourceUri}#favorite`,
    targetUri: target.url,
    title: target.name,
    scene: {
      contractVersion: 1,
      resourceUri: target.url,
      containerUri: `${POD_ROOT}Documents/`,
      workspaceUri: null,
      anchor: null,
    },
    createdAt: '2026-08-05T00:00:00.000Z',
  };
  const repository = makeRepository({
    readText: jest.fn().mockResolvedValue({
      url: resourceUri,
      content: renderFilesFavoriteTurtle(persisted),
      mimeType: 'text/turtle',
      etag: '"favorite-v1"',
      byteCount: 1,
      readOnly: true,
    }),
  });
  const service = new FavoriteService(repository, {
    head: jest.fn().mockResolvedValue(true),
    putContainer: jest.fn(),
    request: jest.fn().mockResolvedValue(response(412)),
  } as unknown as PodClient);

  await expect(service.add(target, `${POD_ROOT}Documents/`)).resolves.toEqual(persisted);
  expect(repository.readText).toHaveBeenCalledWith(resourceUri);
});
