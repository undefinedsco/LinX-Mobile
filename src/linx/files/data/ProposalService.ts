import {
  approveFilesProposal,
  filesDataResourceUri,
  filesWorkflowResourceUris,
  parseFilesApprovalTurtle,
  parseFilesProposalTurtle,
  rejectFilesProposal,
  stageFilesProposalWorkflow,
  type FilesProposal,
  type FilesProposalApplicationResult,
  type FilesWorkflowReadResult,
  type FilesWorkflowTransport,
  type FilesWorkflowWriteInput,
  type FilesWorkflowWriteResult,
} from '../contract';
import type { PodClient } from '../../pod/client';
import { assertPodScopedUrl } from '../../pod/urlSecurity';
import type { PodFileRepositoryProviding } from './PodFileRepository';

const PROPOSAL_CATEGORIES = ['cell', 'vocab', 'source', 'access', 'ai'] as const;

/**
 * React Native adapter for the shared Files workflow use-cases. RDF semantics,
 * ordering, CAS, and idempotency intentionally live in @undefineds.co/models.
 */
export class ProposalService {
  private readonly workflowTransport: FilesWorkflowTransport;

  constructor(
    private readonly repository: PodFileRepositoryProviding,
    client: PodClient,
    private readonly actorWebId: string,
  ) {
    this.workflowTransport = new PodFilesWorkflowTransport(
      client,
      repository.podRootUrl,
    );
  }

  stage(proposal: FilesProposal, signal?: AbortSignal): Promise<FilesProposal> {
    return stageFilesProposalWorkflow({
      proposal,
      podRootUri: this.repository.podRootUrl,
      transport: this.workflowTransport,
      signal,
    });
  }

  async list(signal?: AbortSignal): Promise<FilesProposal[]> {
    const root = filesDataResourceUri(this.repository.podRootUrl, 'proposals/');
    const proposals: FilesProposal[] = [];
    for (const category of PROPOSAL_CATEGORIES) {
      const containerUri = new URL(`${category}/`, root).href;
      let entries;
      try {
        entries = await this.repository.listChildren(containerUri, { signal });
      } catch (error) {
        if (isMissing(error)) continue;
        throw error;
      }
      for (const entry of entries) {
        if (entry.kind !== 'resource') continue;
        try {
          const document = await this.repository.readText(entry.url, { signal });
          const proposal = parseFilesProposalTurtle(document.content, entry.url);
          if (proposal) {
            const approvalUri = filesWorkflowResourceUris({
              podRootUri: this.repository.podRootUrl,
              proposalId: proposal.id,
            }).approvalResourceUri;
            const approval = await this.workflowTransport.readResource(approvalUri, signal);
            const status = approval.status >= 200 && approval.status < 300
              ? parseFilesApprovalTurtle(approval.content, approvalUri)?.status
              : undefined;
            if (!status || status === 'pending') proposals.push(proposal);
          }
        } catch (error) {
          if (signal?.aborted) throw error;
        }
      }
    }
    return proposals.sort((left, right) =>
      left.sequence - right.sequence || left.createdAt.localeCompare(right.createdAt),
    );
  }

  approve(
    proposal: FilesProposal,
    signal?: AbortSignal,
  ): Promise<FilesProposalApplicationResult> {
    return approveFilesProposal({
      proposal,
      podRootUri: this.repository.podRootUrl,
      actorWebId: this.actorWebId,
      transport: this.workflowTransport,
      signal,
    });
  }

  reject(proposal: FilesProposal, signal?: AbortSignal): Promise<void> {
    return rejectFilesProposal({
      proposal,
      podRootUri: this.repository.podRootUrl,
      actorWebId: this.actorWebId,
      transport: this.workflowTransport,
      signal,
    });
  }
}

export class PodFilesWorkflowTransport implements FilesWorkflowTransport {
  constructor(
    private readonly client: PodClient,
    private readonly podRootUrl: string,
  ) {}

  async readResource(
    uri: string,
    signal?: AbortSignal,
  ): Promise<FilesWorkflowReadResult> {
    assertPodScopedUrl(uri, this.podRootUrl);
    const response = await this.client.request(
      uri,
      {
        method: 'GET',
        headers: { Accept: 'text/*, application/json, application/ld+json, application/rdf+xml, */*;q=0.1' },
        signal,
      },
      { podRoot: this.podRootUrl },
    );
    return {
      status: response.status,
      content: await response.text().catch(() => ''),
      contentType: response.headers.get('content-type'),
      etag: response.headers.get('etag'),
    };
  }

  async writeResource(
    input: FilesWorkflowWriteInput,
  ): Promise<FilesWorkflowWriteResult> {
    assertPodScopedUrl(input.uri, this.podRootUrl);
    const response = await this.client.request(
      input.uri,
      {
        method: input.method,
        headers: {
          'Content-Type': input.contentType,
          ...(input.ifMatch ? { 'If-Match': input.ifMatch } : {}),
          ...(input.ifNoneMatch ? { 'If-None-Match': '*' } : {}),
        },
        body: input.content,
        signal: input.signal,
      },
      { podRoot: this.podRootUrl },
    );
    return {
      status: response.status,
      content: await response.text().catch(() => ''),
      etag: response.headers.get('etag'),
    };
  }

  async ensureParentContainers(
    resourceUri: string,
    signal?: AbortSignal,
  ): Promise<void> {
    assertPodScopedUrl(resourceUri, this.podRootUrl);
    const root = new URL(this.podRootUrl);
    const resource = new URL(resourceUri);
    const relative = resource.pathname.slice(root.pathname.length);
    const segments = relative.split('/').slice(0, -1);
    let current = this.podRootUrl;
    for (const segment of segments) {
      if (!segment) continue;
      current = new URL(`${encodeURIComponent(decodeURIComponent(segment))}/`, current).href;
      const head = await this.client.request(
        current,
        { method: 'HEAD', signal },
        { podRoot: this.podRootUrl },
      );
      if (head.ok) continue;
      if (head.status !== 404 && head.status !== 410) {
        throw new Error(`Files container HEAD failed (${head.status}).`);
      }
      const created = await this.client.request(
        current,
        {
          method: 'PUT',
          headers: {
            'Content-Type': 'text/turtle',
            'If-None-Match': '*',
            Link: '<http://www.w3.org/ns/ldp#BasicContainer>; rel="type"',
          },
          body: '<> a <http://www.w3.org/ns/ldp#BasicContainer> .',
          signal,
        },
        { podRoot: this.podRootUrl },
      );
      if (!created.ok && created.status !== 412) {
        throw new Error(`Files container creation failed (${created.status}).`);
      }
    }
  }
}

function isMissing(error: unknown): boolean {
  return typeof error === 'object' && error !== null && (
    ('status' in error && (error.status === 404 || error.status === 410)) ||
    ('code' in error && String(error.code).toLowerCase() === 'missing')
  );
}
