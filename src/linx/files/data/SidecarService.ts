import {
  createFilesAccessProposal,
  isFilesUriWithinStorage,
  resolveFilesResourceSidecars,
  type FilesAccessProposal,
  type FilesResourceSidecars,
} from '../contract';
import type {PodClient} from '../../pod/client';
import type {PodFileEntry} from '../domain';
import type {PodFileRepositoryProviding} from './PodFileRepository';
import type {ProposalService} from './ProposalService';

export type FilesSidecarExistence =
  | {kind: 'exists'; status: number}
  | {kind: 'missing'}
  | {kind: 'inaccessible'; status: number}
  | {kind: 'unknown'; status: number};

export interface FilesSidecarDocument {
  uri: string;
  existence: FilesSidecarExistence;
  content: string | null;
  mimeType: string | null;
  etag: string | null;
}

export type FilesAccessProvider = 'acl' | 'acr' | 'unknown';

export interface FilesAccessSource {
  provider: FilesAccessProvider;
  uri: string;
  inheritance: 'direct' | 'inherited-or-candidate';
}

export interface FilesSidecarSnapshot {
  ownerUri: string;
  canonicalSidecars: FilesResourceSidecars;
  actualMeta: FilesSidecarDocument;
  activeAccessSource: FilesAccessSource | null;
  acl: FilesSidecarDocument;
  acr: FilesSidecarDocument;
  wacAllow: string | null;
}

export type FilesAccessAudience = 'public' | 'authenticated' | 'agent';
export type FilesAccessRole = 'viewer' | 'contributor' | 'editor' | 'manager';

export interface FilesAccessRequestDraft {
  audience: FilesAccessAudience;
  agentWebId: string;
  role: FilesAccessRole;
  reason: string;
}

const ACCESS_ROLE_MODES: Record<FilesAccessRole, FilesAccessProposal['modes']> = {
  viewer: ['read'],
  contributor: ['read', 'append'],
  editor: ['read', 'append', 'write'],
  manager: ['read', 'append', 'write', 'control'],
};

const ACCESS_LINK_RELATIONS = new Set([
  'acl',
  'http://www.w3.org/ns/auth/acl#accessControl'.toLowerCase(),
  'http://www.w3.org/ns/solid/acp#accessControl'.toLowerCase(),
  'http://www.w3.org/ns/solid/acp#accessControlResource'.toLowerCase(),
]);

const META_LINK_RELATIONS = new Set(['describedby', 'metadata']);

export function filesAccessModes(role: FilesAccessRole): FilesAccessProposal['modes'] {
  return [...ACCESS_ROLE_MODES[role]];
}

export class SidecarService {
  constructor(
    private readonly repository: PodFileRepositoryProviding,
    private readonly client: PodClient,
    private readonly proposals: ProposalService,
  ) {}

  async load(
    entry: PodFileEntry,
    signal?: AbortSignal,
  ): Promise<FilesSidecarSnapshot> {
    const canonicalSidecars = resolveFilesResourceSidecars({
      uri: entry.url,
      kind: entry.kind,
    });
    const ownerResponse = await this.readOwnerHeaders(entry.url, signal);
    const links = parseLinkHeader(ownerResponse.headers.get('link'), entry.url)
      .filter(link => isFilesUriWithinStorage(link.uri, this.repository.podRootUrl));
    const linkedMeta = links.find(link =>
      link.relations.some(relation => META_LINK_RELATIONS.has(relation)),
    )?.uri;
    const linkedAccess = links.find(link =>
      link.relations.some(relation => ACCESS_LINK_RELATIONS.has(relation)),
    )?.uri;

    const [pathMeta, acl, acr] = await Promise.all([
      this.readDocument(canonicalSidecars.metaUri, signal),
      this.readDocument(canonicalSidecars.aclUri, signal),
      this.readDocument(canonicalSidecars.acrUri, signal),
    ]);
    const actualMeta = pathMeta.existence.kind === 'exists' || !linkedMeta ||
      linkedMeta === canonicalSidecars.metaUri
      ? pathMeta
      : await this.readDocument(linkedMeta, signal);
    const activeAccessSource = linkedAccess
      ? {
          provider: providerForUri(linkedAccess),
          uri: linkedAccess,
          inheritance:
            linkedAccess === canonicalSidecars.aclUri ||
            linkedAccess === canonicalSidecars.acrUri
              ? 'direct' as const
              : 'inherited-or-candidate' as const,
        }
      : null;
    return {
      ownerUri: canonicalSidecars.ownerUri,
      canonicalSidecars,
      actualMeta,
      activeAccessSource,
      acl,
      acr,
      wacAllow: ownerResponse.headers.get('wac-allow'),
    };
  }

  async stageAccessRequest(
    snapshot: FilesSidecarSnapshot,
    draft: FilesAccessRequestDraft,
    signal?: AbortSignal,
  ): Promise<FilesAccessProposal> {
    const audienceRef = resolveAudienceReference(draft);
    const target = policyTarget(snapshot);
    const current = await this.proposals.list(signal);
    const sequence = current.reduce(
      (maximum, proposal) => Math.max(maximum, proposal.sequence),
      0,
    ) + 1;
    const proposal = createFilesAccessProposal({
      podRootUri: this.repository.podRootUrl,
      label: `${draft.audience}-${draft.role}`,
      sequence,
      createdAt: new Date().toISOString(),
      baseEtag: target.document.etag,
      ownerUri: snapshot.ownerUri,
      activePolicyUri: snapshot.activeAccessSource?.uri,
      targetPolicyUri: target.document.uri,
      provider: target.provider,
      audience: draft.audience,
      audienceRef,
      role: draft.role,
      modes: filesAccessModes(draft.role),
      reason: draft.reason.trim() || `Request ${draft.role} access`,
    });
    const staged = await this.proposals.stage(proposal, signal);
    if (staged.kind !== 'access-policy-proposal') {
      throw new Error('The staged proposal did not preserve its Access kind.');
    }
    return staged;
  }

  targetProvider(snapshot: FilesSidecarSnapshot): FilesAccessProvider {
    return policyTarget(snapshot).provider;
  }

  private async readOwnerHeaders(
    uri: string,
    signal?: AbortSignal,
  ): Promise<Response> {
    let response = await this.client.request(
      uri,
      {method: 'HEAD', signal},
      {podRoot: this.repository.podRootUrl},
    );
    if (response.status === 405) {
      response = await this.client.request(
        uri,
        {method: 'GET', headers: {Range: 'bytes=0-0'}, signal},
        {podRoot: this.repository.podRootUrl},
      );
    }
    if (!response.ok) {
      throw new Error(`Resource headers failed (${response.status}).`);
    }
    return response;
  }

  private async readDocument(
    uri: string,
    signal?: AbortSignal,
  ): Promise<FilesSidecarDocument> {
    if (!isFilesUriWithinStorage(uri, this.repository.podRootUrl)) {
      throw new Error('Sidecar URI is outside the selected storage.');
    }
    const response = await this.client.request(
      uri,
      {
        method: 'GET',
        headers: {
          Accept: 'text/turtle, application/ld+json, application/rdf+xml, text/plain;q=0.8, */*;q=0.1',
        },
        signal,
      },
      {podRoot: this.repository.podRootUrl},
    );
    const existence = existenceForStatus(response.status);
    return {
      uri,
      existence,
      content: response.ok ? await response.text() : null,
      mimeType: response.headers.get('content-type'),
      etag: response.headers.get('etag'),
    };
  }
}

function policyTarget(snapshot: FilesSidecarSnapshot): {
  provider: FilesAccessProvider;
  document: FilesSidecarDocument;
} {
  const active = snapshot.activeAccessSource;
  if (active?.inheritance === 'direct') {
    if (active.provider === 'acr') return {provider: 'acr', document: snapshot.acr};
    if (active.provider === 'acl') return {provider: 'acl', document: snapshot.acl};
  }
  if (active?.provider === 'acr') return {provider: 'acr', document: snapshot.acr};
  if (snapshot.acr.existence.kind === 'exists') {
    return {provider: 'acr', document: snapshot.acr};
  }
  return {provider: 'acl', document: snapshot.acl};
}

function resolveAudienceReference(draft: FilesAccessRequestDraft): string {
  if (draft.audience === 'public') return 'http://xmlns.com/foaf/0.1/Agent';
  if (draft.audience === 'authenticated') {
    return 'http://www.w3.org/ns/auth/acl#AuthenticatedAgent';
  }
  const value = draft.agentWebId.trim();
  let parsed: URL;
  try {
    parsed = new URL(value);
  } catch {
    throw new Error('Enter an absolute Agent WebID.');
  }
  if (parsed.protocol !== 'https:' && parsed.protocol !== 'http:') {
    throw new Error('Enter an absolute Agent WebID.');
  }
  return value;
}

function providerForUri(uri: string): FilesAccessProvider {
  const path = new URL(uri).pathname.toLowerCase();
  if (path.endsWith('.acl')) return 'acl';
  if (path.endsWith('.acr')) return 'acr';
  return 'unknown';
}

function existenceForStatus(status: number): FilesSidecarExistence {
  if (status >= 200 && status < 300) return {kind: 'exists', status};
  if (status === 401 || status === 403) return {kind: 'inaccessible', status};
  if (status === 404 || status === 410) return {kind: 'missing'};
  return {kind: 'unknown', status};
}

interface ParsedLink {
  uri: string;
  relations: string[];
}

function parseLinkHeader(header: string | null, baseUri: string): ParsedLink[] {
  if (!header) return [];
  const result: ParsedLink[] = [];
  const pattern = /<([^>]+)>\s*;\s*rel\s*=\s*(?:"([^"]+)"|([^;,\s]+))/gi;
  for (const match of header.matchAll(pattern)) {
    try {
      result.push({
        uri: new URL(match[1], baseUri).href,
        relations: (match[2] ?? match[3] ?? '')
          .split(/\s+/)
          .filter(Boolean)
          .map(relation => relation.toLowerCase()),
      });
    } catch {
      // Ignore malformed Link targets while keeping conventional candidates.
    }
  }
  return result;
}
