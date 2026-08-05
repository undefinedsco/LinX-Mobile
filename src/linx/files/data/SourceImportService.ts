import {
  createFilesBinarySourcePlaceholderSnapshot,
  createFilesSourceIngestPlan,
  createFilesTextSourceSnapshot,
  parseFilesSourceIngestManifestTurtle,
  parseFilesSourceLinkedCardTurtle,
  renderFilesSourceIngestManifestTurtle,
  renderFilesSourceLinkedCardTurtle,
  type FilesSourceIngestKind,
  type FilesSourceIngestPlan,
  type FilesSourceIngestSnapshot,
  type FilesWorkflowWriteInput,
} from '../contract';
import type {PodClient} from '../../pod/client';
import {podFileTransfer, type TransferResult} from '../native/PodFileTransfer';
import type {
  PodFileEntry,
} from '../domain/types';
import type {PodFileRepositoryProviding} from './PodFileRepository';
import {PodFilesWorkflowTransport, ProposalService} from './ProposalService';

const MAX_TEXT_INPUT_BYTES = 2 * 1024 * 1024;
const SOURCE_TIMEOUT_MS = 60_000;

export interface SourceExtractionAdapterInput {
  localUri: string;
  sourceUri: string;
  title: string;
  sourceKind: Exclude<FilesSourceIngestKind, 'url'>;
  mimeType: string;
  byteCount: number;
  sourceHash: string;
}

export type SourceExtractionAdapter = (
  input: SourceExtractionAdapterInput,
) => Promise<string | undefined>;

export interface SourceImportResult {
  plan: FilesSourceIngestPlan;
  entry: PodFileEntry;
}

/**
 * Native-streamed external source ingest. No Pod Authorization/Cookie headers
 * are sent to source hosts; canonical body writes remain behind approval.
 */
export class SourceImportService {
  private readonly transport: PodFilesWorkflowTransport;

  constructor(
    private readonly repository: PodFileRepositoryProviding,
    client: PodClient,
    private readonly proposals: ProposalService,
    private readonly extractionAdapter?: SourceExtractionAdapter,
  ) {
    this.transport = new PodFilesWorkflowTransport(client, repository.podRootUrl);
  }

  async importSource(input: {
    sourceUri: string;
    title: string;
    sourceKind: FilesSourceIngestKind;
    containerUri: string;
    signal?: AbortSignal;
  }): Promise<SourceImportResult> {
    const sourceUri = validateSourceUri(input.sourceUri);
    const requestId = `source-${Date.now()}-${Math.random().toString(36).slice(2, 9)}`;
    const onAbort = () => podFileTransfer.cancel(requestId);
    input.signal?.addEventListener('abort', onAbort, {once: true});
    let localUri: string | undefined;
    try {
      const download = await podFileTransfer.downloadExternalSource({
        requestId,
        url: sourceUri,
        suggestedFileName: sourceFileName(sourceUri, input.sourceKind),
        timeoutMs: SOURCE_TIMEOUT_MS,
      });
      if (download.status < 200 || download.status >= 300 || !download.localUri) {
        throw new Error(`Source could not be read (HTTP ${download.status}).`);
      }
      localUri = download.localUri;
      const mimeType = normalizedMime(
        header(download, 'content-type') ?? defaultMime(input.sourceKind),
      );
      const shouldReadText = input.sourceKind === 'url' || isReadableText(mimeType);
      const inspection = await podFileTransfer.inspectTemporaryFile(
        localUri,
        shouldReadText ? MAX_TEXT_INPUT_BYTES : 0,
      );
      if (inspection.byteCount <= 0) throw new Error('Source is empty.');
      if (shouldReadText && inspection.text == null) {
        throw new Error(`Source text is larger than ${MAX_TEXT_INPUT_BYTES} bytes.`);
      }
      const snapshot = await this.snapshot({
        sourceUri,
        title: input.title,
        sourceKind: input.sourceKind,
        mimeType,
        localUri,
        byteCount: inspection.byteCount,
        binarySourceHash: inspection.sourceHash,
        text: inspection.text,
      });
      const pending = await this.proposals.list(input.signal);
      const sequence = Math.max(-1, ...pending.map(proposal => proposal.sequence)) + 1;
      const snapshotAt = new Date().toISOString();
      const plan = createFilesSourceIngestPlan({
        podRootUri: this.repository.podRootUrl,
        containerUri: input.containerUri,
        sourceUri,
        sourceKind: input.sourceKind,
        title: input.title,
        snapshot,
        sequence,
        snapshotAt,
        baseEtag: null,
      });
      await this.ensureManifest(plan, input.signal);
      await this.proposals.stage(plan.sourceProposal, input.signal);
      await this.createCard(plan, input.signal);
      return {
        plan,
        entry: {
          id: plan.targetResourceUri,
          url: plan.targetResourceUri,
          name: decodeURIComponent(new URL(plan.targetResourceUri).pathname.split('/').pop() ?? plan.title),
          kind: 'resource',
          semanticKind: 'source-linked-card',
          openMode: 'source-linked-card-preview',
          tags: [],
          metadata: {
            mimeType: 'text/turtle',
            byteCount: renderFilesSourceLinkedCardTurtle(plan).length,
          },
        },
      };
    } finally {
      input.signal?.removeEventListener('abort', onAbort);
      if (localUri) await podFileTransfer.removeTemporaryFile(localUri).catch(() => undefined);
    }
  }

  private async snapshot(input: {
    sourceUri: string;
    title: string;
    sourceKind: FilesSourceIngestKind;
    mimeType: string;
    localUri: string;
    byteCount: number;
    binarySourceHash: string;
    text?: string;
  }): Promise<FilesSourceIngestSnapshot> {
    if (input.text != null) {
      return createFilesTextSourceSnapshot({
        title: input.title,
        sourceUri: input.sourceUri,
        text: input.text,
        mimeType: input.mimeType,
      });
    }
    if (input.sourceKind !== 'url' && this.extractionAdapter) {
      const markdown = await this.extractionAdapter({
        localUri: input.localUri,
        sourceUri: input.sourceUri,
        title: input.title,
        sourceKind: input.sourceKind,
        mimeType: input.mimeType,
        byteCount: input.byteCount,
        sourceHash: input.binarySourceHash,
      });
      if (markdown?.trim()) {
        return createFilesTextSourceSnapshot({
          title: input.title,
          sourceUri: input.sourceUri,
          text: markdown,
          mimeType: input.mimeType,
          sourceHash: input.binarySourceHash,
        });
      }
    }
    if (input.sourceKind === 'url') throw new Error('Web source is not readable text.');
    return createFilesBinarySourcePlaceholderSnapshot({
      title: input.title,
      sourceUri: input.sourceUri,
      sourceKind: input.sourceKind,
      mimeType: input.mimeType,
      byteLength: input.byteCount,
      sourceHash: input.binarySourceHash,
      adapterFailure:
        input.sourceKind === 'pdf'
          ? 'PDF extraction adapter returned no text; OCR is not included.'
          : 'No native Office extraction adapter is installed.',
    });
  }

  private async ensureManifest(
    plan: FilesSourceIngestPlan,
    signal?: AbortSignal,
  ): Promise<void> {
    const manifest = plan.sourceIngestManifest;
    const content = renderFilesSourceIngestManifestTurtle(manifest);
    const current = await this.transport.readResource(manifest.manifestUri, signal);
    if (current.status >= 200 && current.status < 300) {
      const parsed = parseFilesSourceIngestManifestTurtle(current.content, manifest.manifestUri);
      if (
        parsed &&
        parsed.sourceUri === manifest.sourceUri &&
        parsed.sourceHash === manifest.sourceHash &&
        parsed.ingestVersion === manifest.ingestVersion &&
        (parsed.status === 'partial' || parsed.status === 'complete')
      ) return;
      if (!current.etag) throw new Error('Ingest manifest has no ETag for conflict-safe replacement.');
      await this.requireWrite({
        uri: manifest.manifestUri,
        method: 'PUT',
        content,
        contentType: 'text/turtle',
        ifMatch: current.etag,
        signal,
      });
      return;
    }
    if (current.status !== 404 && current.status !== 410) {
      throw new Error(`Ingest manifest read failed (HTTP ${current.status}).`);
    }
    await this.transport.ensureParentContainers(manifest.manifestUri, signal);
    const created = await this.transport.writeResource({
      uri: manifest.manifestUri,
      method: 'PUT',
      content,
      contentType: 'text/turtle',
      ifNoneMatch: true,
      signal,
    });
    if (created.status >= 200 && created.status < 300) return;
    if (created.status === 412) {
      const raced = await this.transport.readResource(manifest.manifestUri, signal);
      const parsed = parseFilesSourceIngestManifestTurtle(raced.content, manifest.manifestUri);
      if (parsed?.sourceHash === manifest.sourceHash && parsed.ingestVersion === manifest.ingestVersion) return;
    }
    throw new Error(`Ingest manifest create failed (HTTP ${created.status}).`);
  }

  private async createCard(plan: FilesSourceIngestPlan, signal?: AbortSignal): Promise<void> {
    const content = renderFilesSourceLinkedCardTurtle(plan);
    await this.transport.ensureParentContainers(plan.targetResourceUri, signal);
    const created = await this.transport.writeResource({
      uri: plan.targetResourceUri,
      method: 'PUT',
      content,
      contentType: 'text/turtle',
      ifNoneMatch: true,
      signal,
    });
    if (created.status >= 200 && created.status < 300) return;
    if (created.status === 412) {
      const existing = await this.transport.readResource(plan.targetResourceUri, signal);
      const expectedCard = parseFilesSourceLinkedCardTurtle(content);
      const existingCard = parseFilesSourceLinkedCardTurtle(existing.content);
      if (
        existing.status >= 200 && existing.status < 300 &&
        expectedCard && existingCard &&
        sourceCardsEqual(existingCard, expectedCard)
      ) return;
      throw new Error('A different source card already exists with this title.');
    }
    throw new Error(`Source card create failed (HTTP ${created.status}).`);
  }

  private async requireWrite(input: FilesWorkflowWriteInput): Promise<void> {
    const response = await this.transport.writeResource(input);
    if (response.status < 200 || response.status >= 300) {
      throw new Error(`Source workflow write failed (HTTP ${response.status}).`);
    }
  }
}

function sourceCardsEqual(
  left: NonNullable<ReturnType<typeof parseFilesSourceLinkedCardTurtle>>,
  right: NonNullable<ReturnType<typeof parseFilesSourceLinkedCardTurtle>>,
): boolean {
  return left.title === right.title &&
    left.sourceUri === right.sourceUri &&
    left.mimeType === right.mimeType &&
    left.sourceKind === right.sourceKind &&
    left.sourceHash === right.sourceHash &&
    left.ingestVersion === right.ingestVersion &&
    left.sourceIngestManifestUri === right.sourceIngestManifestUri &&
    left.bodyResourceUri === right.bodyResourceUri &&
    left.createdAt === right.createdAt &&
    left.writesCanonicalContent === right.writesCanonicalContent;
}

function validateSourceUri(value: string): string {
  let uri: URL;
  try {
    uri = new URL(value.trim());
  } catch {
    throw new Error('Enter a valid source URL.');
  }
  if (
    (uri.protocol !== 'https:' && uri.protocol !== 'http:') ||
    uri.username || uri.password || uri.hash
  ) throw new Error('Source URL must be HTTP or HTTPS without credentials or a fragment.');
  return uri.href;
}

function header(result: TransferResult, name: string): string | undefined {
  return result.headers.find(candidate => candidate.name.toLowerCase() === name.toLowerCase())?.value;
}

function normalizedMime(value: string): string {
  return value.split(';')[0]?.trim().toLowerCase() || 'application/octet-stream';
}

function isReadableText(value: string): boolean {
  return value.startsWith('text/') || [
    'application/json',
    'application/ld+json',
    'application/xml',
    'application/xhtml+xml',
    'application/rdf+xml',
  ].includes(value);
}

function defaultMime(kind: FilesSourceIngestKind): string {
  switch (kind) {
    case 'url': return 'text/html';
    case 'pdf': return 'application/pdf';
    case 'doc': return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
    case 'ppt': return 'application/vnd.openxmlformats-officedocument.presentationml.presentation';
  }
  throw new Error('Unsupported source kind.');
}

function sourceFileName(sourceUri: string, kind: FilesSourceIngestKind): string {
  const tail = new URL(sourceUri).pathname.split('/').filter(Boolean).pop();
  if (tail && !/[/\\\0]/.test(tail)) return decodeURIComponent(tail).slice(0, 120) || `source.${kind}`;
  return `source.${kind === 'url' ? 'html' : kind}`;
}
