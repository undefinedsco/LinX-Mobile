import {
  FILES_RECENT_SCOPE,
  classifyFileSemanticKind,
  filesEntryName,
  isFilesUriWithinStorage,
  resolveFilesOpenMode,
  type FilesEntryScope,
  type FilesLocationScope,
} from '../contract';
import type {
  FileOperationOptions,
  PodFileEntry,
  PodFileMetadata,
} from '../domain';
import type { PodFileRepositoryProviding } from './PodFileRepository';

export interface FilesScopeRequest extends FileOperationOptions {
  locationScope: FilesLocationScope;
  entryScope?: FilesEntryScope;
  workspaceContainerUri?: string | null;
}

export class FilesScopeService {
  constructor(private readonly repository: PodFileRepositoryProviding) {}

  async load(request: FilesScopeRequest): Promise<PodFileEntry[]> {
    throwIfAborted(request.signal);
    if (request.entryScope?.kind === 'chat-files') {
      const explicit = await this.loadChatFiles(request.entryScope, request.signal);
      if (
        request.entryScope.workspaceUri.endsWith('/') &&
        isFilesUriWithinStorage(
          request.entryScope.workspaceUri,
          this.repository.podRootUrl,
        )
      ) {
        const workspaceEntries = await this.repository.listChildren(
          request.entryScope.workspaceUri,
          { signal: request.signal },
        );
        return deduplicate([
          ...workspaceEntries.map(entry => ({
            ...entry,
            tags: Array.from(new Set([...(entry.tags ?? []), 'workspace'])),
          })),
          ...explicit,
        ]);
      }
      return explicit;
    }
    switch (request.locationScope.kind) {
      case 'container':
        return this.repository.listChildren(request.locationScope.containerUri, request);
      case 'workspace':
        return this.repository.listChildren(request.locationScope.containerUri, request);
      case 'local-workspace':
        return [];
      case 'recent':
        return this.loadRecent(request.signal);
      case 'all':
        return this.loadAll(request.workspaceContainerUri, request.signal);
    }
  }

  private async loadAll(
    workspaceContainerUri: string | null | undefined,
    signal?: AbortSignal,
  ): Promise<PodFileEntry[]> {
    const containers = [this.repository.podRootUrl];
    if (
      workspaceContainerUri &&
      workspaceContainerUri !== this.repository.podRootUrl &&
      isFilesUriWithinStorage(workspaceContainerUri, this.repository.podRootUrl)
    ) {
      containers.push(workspaceContainerUri);
    }
    const results = await Promise.all(
      containers.map(containerUri =>
        this.repository.listChildren(containerUri, { signal }),
      ),
    );
    return deduplicate(results.flat());
  }

  private async loadRecent(signal?: AbortSignal): Promise<PodFileEntry[]> {
    const limits = FILES_RECENT_SCOPE as Extract<
      FilesLocationScope,
      { kind: 'recent' }
    >;
    let scanned = 0;
    let level: Array<{ uri: string; depth: number }> = [
      { uri: this.repository.podRootUrl, depth: 0 },
    ];
    const resources: PodFileEntry[] = [];

    while (level.length > 0 && scanned < limits.scanLimit) {
      throwIfAborted(signal);
      const nextLevel: Array<{ uri: string; depth: number }> = [];
      for (let offset = 0; offset < level.length; offset += limits.concurrencyLimit) {
        const batch = level.slice(offset, offset + limits.concurrencyLimit);
        const batches = await Promise.all(
          batch.map(async current => ({
            current,
            entries: await this.repository.listChildren(current.uri, { signal }),
          })),
        );
        for (const { current, entries } of batches) {
          for (const entry of entries) {
            if (scanned >= limits.scanLimit) break;
            scanned += 1;
            if (entry.kind === 'container') {
              if (current.depth + 1 < limits.depthLimit) {
                nextLevel.push({ uri: entry.url, depth: current.depth + 1 });
              }
            } else {
              resources.push(entry);
            }
          }
        }
      }
      level = nextLevel;
    }

    const enriched = await mapConcurrent(
      resources,
      limits.concurrencyLimit,
      async entry => {
        try {
          const metadata = await this.repository.readMetadata(entry.url, { signal });
          return { ...entry, metadata };
        } catch {
          return entry;
        }
      },
      signal,
    );
    return enriched
      .sort((left, right) =>
        modifiedTime(right.metadata) - modifiedTime(left.metadata) ||
        left.name.localeCompare(right.name),
      )
      .slice(0, limits.displayLimit);
  }

  private async loadChatFiles(
    scope: Extract<FilesEntryScope, { kind: 'chat-files' }>,
    signal?: AbortSignal,
  ): Promise<PodFileEntry[]> {
    const uris = Array.from(
      new Set([...scope.attachmentUris, ...scope.runtimeArtifactUris]),
    ).filter(uri => isFilesUriWithinStorage(uri, this.repository.podRootUrl));
    return mapConcurrent(
      uris,
      4,
      async uri => {
        let metadata: PodFileMetadata | undefined;
        try {
          metadata = await this.repository.readMetadata(uri, { signal });
        } catch {
          // Keep explicit artifacts visible with unavailable metadata.
        }
        return entryForUri(uri, this.repository.podRootUrl, metadata, [
          scope.attachmentUris.includes(uri) ? 'attachment' : 'runtime-artifact',
        ]);
      },
      signal,
    );
  }
}

function entryForUri(
  uri: string,
  podRootUri: string,
  metadata?: PodFileMetadata,
  tags: string[] = [],
): PodFileEntry {
  const kind = uri.endsWith('/') ? 'container' : 'resource';
  const semanticKind = classifyFileSemanticKind({
    uri,
    kind,
    podRootUri,
    mimeType: metadata?.mimeType,
  });
  return {
    id: uri,
    url: uri,
    name: filesEntryName(uri),
    kind,
    semanticKind,
    openMode: resolveFilesOpenMode({ kind, semanticKind, mimeType: metadata?.mimeType }),
    tags,
    metadata,
  };
}

function deduplicate(entries: PodFileEntry[]): PodFileEntry[] {
  const seen = new Set<string>();
  return entries.filter(entry => {
    if (seen.has(entry.url)) return false;
    seen.add(entry.url);
    return true;
  });
}

function modifiedTime(metadata?: PodFileMetadata): number {
  return metadata?.modifiedAt?.getTime() ?? 0;
}

async function mapConcurrent<T, U>(
  input: readonly T[],
  concurrency: number,
  transform: (value: T) => Promise<U>,
  signal?: AbortSignal,
): Promise<U[]> {
  const result = new Array<U>(input.length);
  let cursor = 0;
  const worker = async () => {
    while (cursor < input.length) {
      throwIfAborted(signal);
      const index = cursor++;
      result[index] = await transform(input[index]);
    }
  };
  await Promise.all(
    Array.from({ length: Math.min(concurrency, input.length) }, worker),
  );
  return result;
}

function throwIfAborted(signal?: AbortSignal): void {
  if (signal?.aborted) {
    const error = new Error('Files request cancelled.');
    error.name = 'AbortError';
    throw error;
  }
}
