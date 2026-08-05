import type {PodFileRepositoryProviding} from '../src/linx/files/data/PodFileRepository';
import type {ProposalService} from '../src/linx/files/data/ProposalService';
import {SourceImportService} from '../src/linx/files/data/SourceImportService';
import {podFileTransfer} from '../src/linx/files/native/PodFileTransfer';
import type {PodClient} from '../src/linx/pod/client';

jest.mock('../src/linx/files/native/PodFileTransfer', () => ({
  podFileTransfer: {
    cancel: jest.fn(),
    downloadExternalSource: jest.fn(),
    inspectTemporaryFile: jest.fn(),
    removeTemporaryFile: jest.fn(),
  },
}));

const POD_ROOT = 'https://pod.example/alice/';
const CONTAINER = `${POD_ROOT}private/sources/`;
const mockedTransfer = podFileTransfer as jest.Mocked<typeof podFileTransfer>;

function response(
  status: number,
  body = '',
  headers: Record<string, string> = {},
): Response {
  return {
    status,
    ok: status >= 200 && status < 300,
    headers: new Headers(headers),
    text: jest.fn().mockResolvedValue(body),
  } as unknown as Response;
}

function repository(): PodFileRepositoryProviding {
  return {podRootUrl: POD_ROOT} as PodFileRepositoryProviding;
}

beforeEach(() => {
  jest.clearAllMocks();
  mockedTransfer.downloadExternalSource.mockResolvedValue({
    status: 200,
    headers: [{name: 'Content-Type', value: 'text/html; charset=utf-8'}],
    localUri: 'file:///protected/linx-source.html',
    finalUrl: 'https://public.example/article',
    bytesTransferred: 20_000,
  });
  mockedTransfer.inspectTemporaryFile.mockResolvedValue({
    byteCount: 20_000,
    sourceHash: 'fnv1a-test-source',
    text: `<html><head><title>Imported page</title><script>${'x'.repeat(100)}</script></head><body><main>${'A'.repeat(20_000)}</main></body></html>`,
  });
  mockedTransfer.removeTemporaryFile.mockResolvedValue(true);
});

test('imports a public web source without credentials, truncates it, and always removes the temporary file', async () => {
  const request = jest.fn(async (_uri: string, init: RequestInit) => {
    if (init.method === 'GET') return response(404);
    if (init.method === 'HEAD') return response(200);
    return response(201, '', {ETag: '"created"'});
  });
  const stage = jest.fn(async proposal => proposal);
  const proposals = {
    list: jest.fn().mockResolvedValue([]),
    stage,
  } as unknown as ProposalService;
  const service = new SourceImportService(
    repository(),
    {request} as unknown as PodClient,
    proposals,
  );

  const result = await service.importSource({
    sourceUri: 'https://public.example/article',
    title: 'Imported page',
    sourceKind: 'url',
    containerUri: CONTAINER,
  });

  expect(mockedTransfer.downloadExternalSource).toHaveBeenCalledWith(
    expect.objectContaining({
      url: 'https://public.example/article',
      timeoutMs: 60_000,
    }),
  );
  const sourceDownload = mockedTransfer.downloadExternalSource.mock.calls[0][0];
  expect(sourceDownload).not.toHaveProperty('headers');
  expect(result.plan.sourceProposal.proposedContent).toHaveLength(12_000);
  expect(result.plan.sourceProposal.proposedContent).toContain('# Imported page');
  expect(result.plan.sourceProposal.proposedContent).not.toContain('<script>');
  expect(result.plan.writesCanonicalContent).toBe(false);
  expect(stage).toHaveBeenCalledWith(result.plan.sourceProposal, undefined);
  expect(mockedTransfer.removeTemporaryFile).toHaveBeenCalledWith(
    'file:///protected/linx-source.html',
  );
});

test('removes the protected temporary source when proposal staging fails', async () => {
  const request = jest.fn(async (_uri: string, init: RequestInit) => {
    if (init.method === 'GET') return response(404);
    if (init.method === 'HEAD') return response(200);
    return response(201);
  });
  const service = new SourceImportService(
    repository(),
    {request} as unknown as PodClient,
    {
      list: jest.fn().mockResolvedValue([]),
      stage: jest.fn().mockRejectedValue(new Error('proposal write failed')),
    } as unknown as ProposalService,
  );

  await expect(service.importSource({
    sourceUri: 'https://public.example/article',
    title: 'Imported page',
    sourceKind: 'url',
    containerUri: CONTAINER,
  })).rejects.toThrow('proposal write failed');

  expect(mockedTransfer.removeTemporaryFile).toHaveBeenCalledWith(
    'file:///protected/linx-source.html',
  );
});

test('accepts a semantically identical Pod-normalized source card on retry', async () => {
  let cardContent = '';
  const request = jest.fn(async (uri: string, init: RequestInit) => {
    if (init.method === 'GET') {
      return uri.endsWith('.card.ttl') && cardContent
        ? response(200, `# normalized by Pod\n${cardContent}`)
        : response(404);
    }
    if (init.method === 'HEAD') return response(200);
    if (init.method === 'PUT' && uri.endsWith('.card.ttl')) {
      cardContent = String(init.body);
      return response(412);
    }
    return response(201);
  });
  const service = new SourceImportService(
    repository(),
    {request} as unknown as PodClient,
    {
      list: jest.fn().mockResolvedValue([]),
      stage: jest.fn(async proposal => proposal),
    } as unknown as ProposalService,
  );

  await expect(service.importSource({
    sourceUri: 'https://public.example/article',
    title: 'Imported page',
    sourceKind: 'url',
    containerUri: CONTAINER,
  })).resolves.toMatchObject({entry: {semanticKind: 'source-linked-card'}});
});

test('rejects credential-bearing source URLs before starting a native download', async () => {
  const service = new SourceImportService(
    repository(),
    {request: jest.fn()} as unknown as PodClient,
    {list: jest.fn(), stage: jest.fn()} as unknown as ProposalService,
  );

  await expect(service.importSource({
    sourceUri: 'https://alice:secret@public.example/article',
    title: 'Unsafe',
    sourceKind: 'url',
    containerUri: CONTAINER,
  })).rejects.toThrow('without credentials');

  expect(mockedTransfer.downloadExternalSource).not.toHaveBeenCalled();
});
