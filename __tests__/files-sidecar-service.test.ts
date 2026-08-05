import {SidecarService} from '../src/linx/files/data/SidecarService';
import type {PodFileRepositoryProviding} from '../src/linx/files/data/PodFileRepository';
import type {ProposalService} from '../src/linx/files/data/ProposalService';
import type {PodClient} from '../src/linx/pod/client';

const podRoot = 'https://pod.example/alice/';
const ownerUri = `${podRoot}private/people.ttl`;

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
  return {podRootUrl: podRoot} as PodFileRepositoryProviding;
}

test('loads linked metadata and reports the active ACP source without applying it', async () => {
  const request = jest.fn(async (uri: string, init: RequestInit) => {
    if (uri === ownerUri && init.method === 'HEAD') {
      return response(200, '', {
        Link: [
          '<./people.ttl.metadata>; rel="describedby"',
          '<../policies/people.acr>; rel="http://www.w3.org/ns/solid/acp#accessControl"',
        ].join(', '),
        'WAC-Allow': 'user="read"',
      });
    }
    if (uri === `${ownerUri}.metadata`) {
      return response(200, '<#entry> <https://schema.org/name> "People" .', {
        'Content-Type': 'text/turtle',
        ETag: '"meta-1"',
      });
    }
    if (uri === `${ownerUri}.acr`) {
      return response(200, '<#acr> a <https://www.w3.org/ns/solid/acp#AccessControlResource> .', {
        'Content-Type': 'text/turtle',
        ETag: '"acr-1"',
      });
    }
    return response(404);
  });
  const proposals = {
    list: jest.fn().mockResolvedValue([]),
    stage: jest.fn(),
  } as unknown as ProposalService;
  const service = new SidecarService(
    repository(),
    {request} as unknown as PodClient,
    proposals,
  );

  const snapshot = await service.load({
    id: ownerUri,
    url: ownerUri,
    name: 'people.ttl',
    kind: 'resource',
  });

  expect(snapshot.actualMeta).toMatchObject({
    uri: `${ownerUri}.metadata`,
    content: '<#entry> <https://schema.org/name> "People" .',
  });
  expect(snapshot.activeAccessSource).toEqual({
    provider: 'acr',
    uri: `${podRoot}policies/people.acr`,
    inheritance: 'inherited-or-candidate',
  });
  expect(service.targetProvider(snapshot)).toBe('acr');
  expect(snapshot.wacAllow).toBe('user="read"');
});

test('stages an immutable access workflow and targets WAC only when no ACR is active', async () => {
  const proposalStage = jest.fn(async proposal => proposal);
  const proposals = {
    list: jest.fn().mockResolvedValue([{sequence: 8}]),
    stage: proposalStage,
  } as unknown as ProposalService;
  const service = new SidecarService(
    repository(),
    {request: jest.fn()} as unknown as PodClient,
    proposals,
  );
  const missing = (uri: string) => ({
    uri,
    existence: {kind: 'missing' as const},
    content: null,
    mimeType: null,
    etag: null,
  });
  const snapshot = {
    ownerUri,
    canonicalSidecars: {
      ownerUri,
      metaUri: `${podRoot}private/.meta/people.ttl.ttl`,
      aclUri: `${ownerUri}.acl`,
      acrUri: `${ownerUri}.acr`,
    },
    actualMeta: missing(`${podRoot}private/.meta/people.ttl.ttl`),
    activeAccessSource: null,
    acl: {...missing(`${ownerUri}.acl`), etag: '"acl-1"'},
    acr: missing(`${ownerUri}.acr`),
    wacAllow: null,
  };

  const staged = await service.stageAccessRequest(snapshot, {
    audience: 'agent',
    agentWebId: 'https://id.example/bob#me',
    role: 'editor',
    reason: 'Collaborate',
  });

  expect(staged).toMatchObject({
    kind: 'access-policy-proposal',
    sequence: 9,
    targetPolicyUri: `${ownerUri}.acl`,
    provider: 'acl',
    modes: ['read', 'append', 'write'],
    baseEtag: '"acl-1"',
  });
  expect(proposalStage).toHaveBeenCalledWith(staged, undefined);
});
