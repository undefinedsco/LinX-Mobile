import {
  DEFAULT_FILES_SORT,
  MAX_EDITABLE_TEXT_BYTES,
  PodFileError,
  appendFileName,
  asContainerUrl,
  assertUrlWithinPod,
  classifyFileContent,
  decodeUTF8,
  fileNameFromUrl,
  isContainerEntry,
  isContainerUrl,
  isDirectContainerChild,
  isEditableContent,
  isHiddenCompanion,
  mapPodFileError,
  mimeTypeForFileName,
  podFileErrorForStatus,
  sortPodFileEntries,
  validateFileName,
} from '../domain';
import { podFileErrorCopy } from '../copy';
import type {
  FileOperationOptions,
  PodFileEntry,
  PodFileMetadata,
  PodTextDocument,
  TransferProgress,
  UploadCandidate,
} from '../domain';
import { classifyFileSemanticKind, resolveFilesOpenMode } from '../contract';
import {
  buildFilesMetaSidecarCopyPatch,
  filesAppMetaResourceUri,
} from '../contract';
import type {
  FilePodResponse,
  FilePodTransport,
  PodFileDownloadResult,
  PodFileTransfer,
  PodFileTransferProgressEvent,
} from './transport';
import { responseHeader } from './transport';

const LDP_BASIC_CONTAINER =
  '<http://www.w3.org/ns/ldp#BasicContainer>; rel="type"';
const LDP_CONTAINS = 'http://www.w3.org/ns/ldp#contains';
const TRANSFER_FALLBACK_STATUSES = new Set([405, 501]);
const LIST_UNSUPPORTED_STATUSES = new Set([404, 405, 501]);
const MAX_UPLOAD_CONCURRENCY = 3;

export interface CreateFileInput extends FileOperationOptions {
  containerUrl: string;
  name: string;
  contents: string;
  mimeType: string;
}

export interface CreateFolderInput extends FileOperationOptions {
  containerUrl: string;
  name: string;
}

export interface SaveTextInput extends FileOperationOptions {
  document: PodTextDocument;
  contents: string;
}

export interface UploadFilesInput extends FileOperationOptions {
  containerUrl: string;
  candidates: readonly UploadCandidate[];
  onProgress?: (progress: TransferProgress) => void;
}

export interface RenameInput extends FileOperationOptions {
  entry: PodFileEntry;
  name: string;
}

export interface TransferEntryInput extends FileOperationOptions {
  entry: PodFileEntry;
  destinationContainerUrl: string;
  name?: string;
}

export interface DeleteEntryInput extends FileOperationOptions {
  entry: PodFileEntry;
}

export interface PodFileRepositoryProviding {
  readonly podRootUrl: string;
  listChildren(
    containerUrl: string,
    options?: FileOperationOptions,
  ): Promise<PodFileEntry[]>;
  readMetadata(
    url: string,
    options?: FileOperationOptions,
  ): Promise<PodFileMetadata>;
  readText(
    url: string,
    options?: FileOperationOptions,
  ): Promise<PodTextDocument>;
  downloadToCache(url: string, options?: FileOperationOptions): Promise<string>;
  createFile(input: CreateFileInput): Promise<PodFileEntry>;
  createFolder(input: CreateFolderInput): Promise<PodFileEntry>;
  saveText(input: SaveTextInput): Promise<PodTextDocument>;
  uploadFiles(input: UploadFilesInput): Promise<TransferProgress>;
  rename(input: RenameInput): Promise<PodFileEntry>;
  copy(input: TransferEntryInput): Promise<PodFileEntry>;
  move(input: TransferEntryInput): Promise<PodFileEntry>;
  delete(input: DeleteEntryInput): Promise<void>;
}

export class PodFileRepository implements PodFileRepositoryProviding {
  readonly podRootUrl: string;

  private readonly requestIdFactory: () => string;

  constructor(input: {
    podRootUrl: string;
    transport: FilePodTransport;
    transfer: PodFileTransfer;
    requestIdFactory?: () => string;
  }) {
    const root = asContainerUrl(input.podRootUrl);
    assertUrlWithinPod(root, root);
    this.podRootUrl = root;
    this.transport = input.transport;
    this.transfer = input.transfer;
    this.requestIdFactory = input.requestIdFactory ?? defaultRequestId;
  }

  private readonly transport: FilePodTransport;
  private readonly transfer: PodFileTransfer;

  async listChildren(
    containerUrl: string,
    options: FileOperationOptions = {},
  ): Promise<PodFileEntry[]> {
    const container = this.validatedContainer(containerUrl);
    const endpoint = new URL('-/sparql', container).toString();
    assertUrlWithinPod(endpoint, this.podRootUrl);
    const response = await this.send({
      url: endpoint,
      method: 'POST',
      headers: {
        Accept: 'application/sparql-results+json',
        'Content-Type': 'application/sparql-query',
      },
      body: containedResourcesQuery(container),
      signal: options.signal,
    });
    if (LIST_UNSUPPORTED_STATUSES.has(response.status)) {
      throw new PodFileError('unsupportedProvider', undefined, response.status);
    }
    this.requireSuccess(response);

    const bindings = parseBindings(response.body);
    const seen = new Set<string>();
    const entries: PodFileEntry[] = [];
    for (const binding of bindings) {
      const value = binding.resource?.value;
      if (
        typeof value !== 'string' ||
        seen.has(value) ||
        !this.contains(value) ||
        !isDirectContainerChild(value, container) ||
        isHiddenCompanion(value)
      ) {
        continue;
      }
      seen.add(value);
      entries.push(entryForUrl(value, undefined, this.podRootUrl));
    }
    return sortPodFileEntries(entries, DEFAULT_FILES_SORT);
  }

  async readMetadata(
    url: string,
    options: FileOperationOptions = {},
  ): Promise<PodFileMetadata> {
    this.validateUrl(url);
    const response = await this.send({
      url,
      method: 'HEAD',
      signal: options.signal,
    });
    this.requireSuccess(response);
    return metadataFromResponse(response);
  }

  async readText(
    url: string,
    options: FileOperationOptions = {},
  ): Promise<PodTextDocument> {
    this.validateUrl(url);
    if (isContainerUrl(url)) {
      throw new PodFileError('unsupportedOperation');
    }

    const head = await this.readMetadata(url, options);
    if (
      head.byteCount !== undefined &&
      head.byteCount > MAX_EDITABLE_TEXT_BYTES
    ) {
      throw new PodFileError(
        'tooLarge',
        undefined,
        undefined,
        MAX_EDITABLE_TEXT_BYTES,
      );
    }

    const hintedKind = classifyFileContent({
      url,
      mimeType: head.mimeType,
    });
    if (!isReadableTextKind(hintedKind)) {
      throw new PodFileError('unsupportedOperation');
    }

    const response = await this.send({
      url,
      method: 'GET',
      headers: {
        Accept:
          'text/*, application/json, application/ld+json, application/rdf+xml;q=0.9, */*;q=0.1',
      },
      signal: options.signal,
    });
    this.requireSuccess(response);
    const content = response.bodyBytes
      ? decodeUTF8(response.bodyBytes)
      : response.body ?? '';
    const byteCount = response.bodyBytes?.byteLength ?? utf8ByteLength(content);
    if (byteCount > MAX_EDITABLE_TEXT_BYTES) {
      throw new PodFileError(
        'tooLarge',
        undefined,
        undefined,
        MAX_EDITABLE_TEXT_BYTES,
      );
    }

    const responseMetadata = metadataFromResponse(response, head);
    const mimeType =
      responseMetadata.mimeType ??
      head.mimeType ??
      mimeTypeForFileName(fileNameFromUrl(url));
    const contentKind = classifyFileContent({ url, mimeType });
    if (!isReadableTextKind(contentKind)) {
      throw new PodFileError('unsupportedOperation');
    }
    const etag = responseMetadata.etag ?? head.etag ?? '';
    return {
      url,
      content,
      mimeType,
      etag,
      byteCount,
      readOnly:
        etag === '' ||
        contentKind === 'rdf' ||
        !isEditableContent({ url, mimeType, byteCount }),
    };
  }

  async downloadToCache(
    url: string,
    options: FileOperationOptions = {},
  ): Promise<string> {
    this.validateUrl(url);
    if (isContainerUrl(url)) {
      throw new PodFileError('unsupportedOperation');
    }
    throwIfAborted(options.signal);

    let result: PodFileDownloadResult | undefined;
    try {
      result = await this.transfer.download({
        requestId: this.requestIdFactory(),
        podRootUrl: this.podRootUrl,
        url,
        suggestedName: fileNameFromUrl(url),
        headers: { Accept: '*/*' },
        signal: options.signal,
      });
      if (!isSuccess(result.status)) {
        throw podFileErrorForStatus(result.status, result.body);
      }
      return result.localUri;
    } catch (error) {
      if (result?.localUri) {
        await this.bestEffortRemove(result.localUri);
      }
      throw mapPodFileError(error);
    }
  }

  async createFile(input: CreateFileInput): Promise<PodFileEntry> {
    const container = this.validatedContainer(input.containerUrl);
    const destination = appendFileName(container, input.name, false);
    this.validateUrl(destination);
    const byteCount = utf8ByteLength(input.contents);
    if (byteCount > MAX_EDITABLE_TEXT_BYTES) {
      throw new PodFileError(
        'tooLarge',
        undefined,
        undefined,
        MAX_EDITABLE_TEXT_BYTES,
      );
    }
    if (
      !isEditableContent({
        url: destination,
        mimeType: input.mimeType,
        byteCount,
      })
    ) {
      throw new PodFileError('unsupportedOperation');
    }
    validateJSONIfNeeded(destination, input.mimeType, input.contents);

    const response = await this.send({
      url: destination,
      method: 'PUT',
      headers: {
        'Content-Type': input.mimeType,
        'If-None-Match': '*',
      },
      body: input.contents,
      signal: input.signal,
    });
    this.requireSuccess(response);
    return entryForUrl(destination, {
      ...metadataFromResponse(response),
      mimeType: responseHeader(response, 'Content-Type') ?? input.mimeType,
      byteCount,
    }, this.podRootUrl);
  }

  async createFolder(input: CreateFolderInput): Promise<PodFileEntry> {
    const container = this.validatedContainer(input.containerUrl);
    const name = validateFileName(input.name);
    const destination = appendFileName(container, name, true);
    this.validateUrl(destination);

    let response = await this.send({
      url: destination,
      method: 'MKCOL',
      headers: { 'If-None-Match': '*' },
      signal: input.signal,
    });
    if (TRANSFER_FALLBACK_STATUSES.has(response.status)) {
      response = await this.send({
        url: container,
        method: 'POST',
        headers: {
          'Content-Type': 'text/turtle',
          Link: LDP_BASIC_CONTAINER,
          Slug: name,
        },
        body: '',
        signal: input.signal,
      });
    }
    this.requireSuccess(response);

    const location = responseHeader(response, 'Location');
    const resolved = location
      ? new URL(location, container).toString()
      : destination;
    const resolvedContainer = asContainerUrl(resolved);
    this.validateUrl(resolvedContainer);
    if (!isDirectContainerChild(resolvedContainer, container)) {
      throw new PodFileError('outsidePod');
    }
    return entryForUrl(resolvedContainer, undefined, this.podRootUrl);
  }

  async saveText(input: SaveTextInput): Promise<PodTextDocument> {
    const { document, contents } = input;
    this.validateUrl(document.url);
    if (
      document.readOnly ||
      classifyFileContent({
        url: document.url,
        mimeType: document.mimeType,
      }) === 'rdf'
    ) {
      throw new PodFileError('unsupportedOperation');
    }
    if (document.etag === '') {
      throw new PodFileError('conflict');
    }
    const byteCount = utf8ByteLength(contents);
    if (byteCount > MAX_EDITABLE_TEXT_BYTES) {
      throw new PodFileError(
        'tooLarge',
        undefined,
        undefined,
        MAX_EDITABLE_TEXT_BYTES,
      );
    }
    validateJSONIfNeeded(document.url, document.mimeType, contents);

    const response = await this.send({
      url: document.url,
      method: 'PUT',
      headers: {
        'Content-Type': document.mimeType,
        'If-Match': document.etag,
      },
      body: contents,
      signal: input.signal,
    });
    this.requireSuccess(response);
    const etag =
      responseHeader(response, 'ETag') ??
      (await this.readMetadata(document.url, { signal: input.signal })).etag ??
      '';
    return {
      ...document,
      content: contents,
      etag,
      byteCount,
      readOnly: etag === '',
    };
  }

  async uploadFiles(input: UploadFilesInput): Promise<TransferProgress> {
    const container = this.validatedContainer(input.containerUrl);
    const candidateTotals = input.candidates.map(candidate =>
      validByteCount(candidate.byteCount),
    );
    const transferredByCandidate = input.candidates.map(() => 0);
    const candidateIndexByRequestId = new Map<string, number>();
    const activeRequestIds = new Set<string>();
    const uploadContainerPromises = new Map<string, Promise<string>>();
    const progress: TransferProgress = {
      totalCount: input.candidates.length,
      completedCount: 0,
      succeededCount: 0,
      failures: [],
      transferredBytes: 0,
      totalBytes: aggregateKnownBytes(candidateTotals),
    };
    input.onProgress?.(snapshotProgress(progress));
    if (input.candidates.length === 0 || input.signal?.aborted) {
      return progress;
    }

    let nextIndex = 0;
    let terminalError: PodFileError | undefined;
    const publishByteProgress = (
      event: PodFileTransferProgressEvent,
    ): void => {
      const index = candidateIndexByRequestId.get(event.requestId);
      if (index === undefined) {
        return;
      }

      const transferredBytes = validByteCount(event.transferredBytes);
      if (transferredBytes === undefined) {
        return;
      }
      const totalBytes = validByteCount(event.totalBytes);
      if (totalBytes !== undefined) {
        candidateTotals[index] = Math.max(totalBytes, transferredBytes);
      }
      transferredByCandidate[index] = Math.max(
        transferredByCandidate[index],
        transferredBytes,
      );
      updateAggregateByteProgress(
        progress,
        transferredByCandidate,
        candidateTotals,
      );
      input.onProgress?.(snapshotProgress(progress));
    };
    const unsubscribe = this.transfer.subscribeProgress(publishByteProgress);
    const worker = async (): Promise<void> => {
      while (!input.signal?.aborted && terminalError === undefined) {
        const index = nextIndex;
        nextIndex += 1;
        if (index >= input.candidates.length) {
          return;
        }
        const candidate = input.candidates[index];
        const requestId = this.requestIdFactory();
        candidateIndexByRequestId.set(requestId, index);
        activeRequestIds.add(requestId);
        try {
          const candidateContainer = await this.uploadContainerForCandidate(
            container,
            candidate,
            uploadContainerPromises,
            input.signal,
          );
          await this.uploadOne(
            candidateContainer,
            candidate,
            requestId,
            input.signal,
          );
          progress.succeededCount += 1;
          const knownTotal = candidateTotals[index];
          if (knownTotal !== undefined) {
            transferredByCandidate[index] = Math.max(
              transferredByCandidate[index],
              knownTotal,
            );
          }
        } catch (error) {
          const mapped = mapPodFileError(error);
          if (mapped.code === 'unauthorized') {
            terminalError ??= mapped;
            await Promise.all(
              [...activeRequestIds]
                .filter(activeRequestId => activeRequestId !== requestId)
                .map(activeRequestId =>
                  this.transfer.cancel(activeRequestId).catch(() => undefined),
                ),
            );
            return;
          }
          if (mapped.code === 'cancelled' || input.signal?.aborted) {
            return;
          }
          progress.failures.push({ candidate, error: mapped });
        } finally {
          activeRequestIds.delete(requestId);
        }
        progress.completedCount += 1;
        updateAggregateByteProgress(
          progress,
          transferredByCandidate,
          candidateTotals,
        );
        input.onProgress?.(snapshotProgress(progress));
      }
    };

    try {
      await Promise.all(
        Array.from(
          {
            length: Math.min(
              MAX_UPLOAD_CONCURRENCY,
              input.candidates.length,
            ),
          },
          () => worker(),
        ),
      );
      if (terminalError !== undefined) {
        throw terminalError;
      }
      return snapshotProgress(progress);
    } finally {
      unsubscribe();
    }
  }

  async rename(input: RenameInput): Promise<PodFileEntry> {
    const destinationContainerUrl = parentContainerUrl(input.entry.url);
    return this.move({
      entry: input.entry,
      destinationContainerUrl,
      name: input.name,
      signal: input.signal,
    });
  }

  copy(input: TransferEntryInput): Promise<PodFileEntry> {
    return this.transferEntry('COPY', input);
  }

  move(input: TransferEntryInput): Promise<PodFileEntry> {
    return this.transferEntry('MOVE', input);
  }

  async delete(input: DeleteEntryInput): Promise<void> {
    this.validateUrl(input.entry.url);
    await this.deleteUrl(
      input.entry.url,
      input.signal,
      input.entry.metadata?.etag,
      false,
    );
    await this.deleteUrl(
      filesAppMetaResourceUri(input.entry.url),
      input.signal,
      undefined,
      true,
    );
  }

  private async transferEntry(
    method: 'COPY' | 'MOVE',
    input: TransferEntryInput,
  ): Promise<PodFileEntry> {
    this.validateUrl(input.entry.url);
    const destinationContainer = this.validatedContainer(
      input.destinationContainerUrl,
    );
    if (
      isContainerEntry(input.entry) &&
      this.isEqualOrDescendant(destinationContainer, input.entry.url)
    ) {
      throw new PodFileError('unsupportedOperation');
    }
    const destination = appendFileName(
      destinationContainer,
      input.name ?? input.entry.name,
      isContainerEntry(input.entry),
    );
    this.validateUrl(destination);
    if (destination === input.entry.url) {
      if (method === 'MOVE') {
        return input.entry;
      }
      throw new PodFileError('conflict');
    }

    const response = await this.send({
      url: input.entry.url,
      method,
      headers: {
        Destination: destination,
        Overwrite: 'F',
      },
      signal: input.signal,
    });
    if (isSuccess(response.status)) {
      let copiedMetaSidecar = false;
      try {
        copiedMetaSidecar = await this.copyMetaSidecar(
          input.entry.url,
          destination,
          input.signal,
        );
        if (method === 'MOVE' && copiedMetaSidecar) {
          await this.deleteUrl(
            filesAppMetaResourceUri(input.entry.url),
            input.signal,
            undefined,
            true,
          );
        }
      } catch (error) {
        await this.rollbackNativeTransfer(
          method,
          input.entry.url,
          destination,
          copiedMetaSidecar,
        );
        throw mapPodFileError(error);
      }
      return entryForUrl(destination, input.entry.metadata, this.podRootUrl);
    }
    if (!TRANSFER_FALLBACK_STATUSES.has(response.status)) {
      this.requireSuccess(response);
    }
    if (isContainerEntry(input.entry)) {
      throw new PodFileError('unsupportedOperation');
    }

    return this.fallbackFileTransfer(method, input, destination);
  }

  private async fallbackFileTransfer(
    method: 'COPY' | 'MOVE',
    input: TransferEntryInput,
    destination: string,
  ): Promise<PodFileEntry> {
    throwIfAborted(input.signal);
    let downloaded: PodFileDownloadResult | undefined;
    let destinationETag: string | undefined;
    try {
      downloaded = await this.transfer.download({
        requestId: this.requestIdFactory(),
        podRootUrl: this.podRootUrl,
        url: input.entry.url,
        suggestedName: input.entry.name,
        headers: { Accept: '*/*' },
        signal: input.signal,
      });
      if (!isSuccess(downloaded.status)) {
        throw podFileErrorForStatus(downloaded.status, downloaded.body);
      }
      const mimeType =
        responseHeader(downloaded, 'Content-Type') ??
        input.entry.metadata?.mimeType ??
        mimeTypeForFileName(input.entry.name);
      const uploaded = await this.transfer.upload({
        requestId: this.requestIdFactory(),
        podRootUrl: this.podRootUrl,
        url: destination,
        candidate: {
          localUri: downloaded.localUri,
          name: fileNameFromUrl(destination),
          mimeType,
          byteCount: input.entry.metadata?.byteCount,
        },
        headers: {
          'Content-Type': mimeType,
          'If-None-Match': '*',
        },
        signal: input.signal,
      });
      if (!isSuccess(uploaded.status)) {
        throw podFileErrorForStatus(uploaded.status, uploaded.body);
      }
      destinationETag = responseHeader(uploaded, 'ETag');

      let copiedMetaSidecar = false;
      try {
        copiedMetaSidecar = await this.copyMetaSidecar(
          input.entry.url,
          destination,
          input.signal,
        );
      } catch (error) {
        await this.cleanupTransferDestination(destination, true, destinationETag);
        throw error;
      }

      if (method === 'MOVE') {
        try {
          await this.deleteUrl(
            input.entry.url,
            input.signal,
            input.entry.metadata?.etag ?? responseHeader(downloaded, 'ETag'),
            false,
          );
        } catch (error) {
          await this.cleanupTransferDestination(
            destination,
            copiedMetaSidecar,
            destinationETag,
          );
          throw error;
        }
        if (copiedMetaSidecar) {
          try {
            await this.deleteUrl(
              filesAppMetaResourceUri(input.entry.url),
              input.signal,
              undefined,
              true,
            );
          } catch (error) {
            await this.restoreFallbackMoveSource(
              input.entry.url,
              downloaded.localUri,
              mimeType,
              input.entry,
            );
            await this.cleanupTransferDestination(destination, true, destinationETag);
            throw error;
          }
        }
      }

      return entryForUrl(destination, {
        ...input.entry.metadata,
        mimeType,
        etag: destinationETag,
      }, this.podRootUrl);
    } catch (error) {
      throw mapPodFileError(error);
    } finally {
      if (downloaded?.localUri) {
        await this.bestEffortRemove(downloaded.localUri);
      }
    }
  }

  private async uploadOne(
    containerUrl: string,
    candidate: UploadCandidate,
    requestId: string,
    signal?: AbortSignal,
  ): Promise<PodFileEntry> {
    throwIfAborted(signal);
    const name = validateFileName(candidate.name);
    const destination = appendFileName(containerUrl, name, false);
    this.validateUrl(destination);
    const mimeType = candidate.mimeType ?? mimeTypeForFileName(name);
    const response = await this.transfer.upload({
      requestId,
      podRootUrl: this.podRootUrl,
      url: destination,
      candidate: { ...candidate, name, mimeType },
      headers: {
        'Content-Type': mimeType,
        'If-None-Match': '*',
      },
      signal,
    });
    if (!isSuccess(response.status)) {
      throw podFileErrorForStatus(response.status, response.body);
    }
    return entryForUrl(destination, {
      ...metadataFromResponse(response),
      mimeType,
      byteCount: candidate.byteCount,
    }, this.podRootUrl);
  }

  private async uploadContainerForCandidate(
    rootContainerUrl: string,
    candidate: UploadCandidate,
    cache: Map<string, Promise<string>>,
    signal?: AbortSignal,
  ): Promise<string> {
    if (!candidate.relativePath) return rootContainerUrl;
    const segments = candidate.relativePath.split('/');
    if (segments.length < 2 || segments.at(-1) !== candidate.name) {
      throw new PodFileError('invalidName');
    }
    const folders = segments.slice(0, -1).map(validateFileName);
    let current = rootContainerUrl;
    for (const folder of folders) {
      const destination = appendFileName(current, folder, true);
      let promise = cache.get(destination);
      if (!promise) {
        const parent = current;
        promise = this.ensureUploadContainer(parent, folder, destination, signal);
        cache.set(destination, promise);
      }
      current = await promise;
    }
    return current;
  }

  private async ensureUploadContainer(
    parentUrl: string,
    name: string,
    destinationUrl: string,
    signal?: AbortSignal,
  ): Promise<string> {
    const existing = await this.send({ url: destinationUrl, method: 'HEAD', signal });
    if (isSuccess(existing.status)) return destinationUrl;
    if (existing.status !== 404 && existing.status !== 410) this.requireSuccess(existing);
    try {
      await this.createFolder({ containerUrl: parentUrl, name, signal });
      return destinationUrl;
    } catch (error) {
      if (mapPodFileError(error).code !== 'conflict') throw error;
      const raced = await this.send({ url: destinationUrl, method: 'HEAD', signal });
      this.requireSuccess(raced);
      return destinationUrl;
    }
  }

  private async copyMetaSidecar(
    sourceOwnerUrl: string,
    destinationOwnerUrl: string,
    signal?: AbortSignal,
  ): Promise<boolean> {
    const sourceMetaUrl = filesAppMetaResourceUri(sourceOwnerUrl);
    const destinationMetaUrl = filesAppMetaResourceUri(destinationOwnerUrl);
    const source = await this.send({
      url: sourceMetaUrl,
      method: 'GET',
      headers: {
        Accept: 'text/turtle, text/plain;q=0.9, application/ld+json;q=0.8, */*;q=0.1',
      },
      signal,
    });
    if (source.status === 404 || source.status === 410) return false;
    this.requireSuccess(source);
    const sourceContent = source.bodyBytes
      ? decodeUTF8(source.bodyBytes)
      : source.body ?? '';
    const patch = buildFilesMetaSidecarCopyPatch({
      sourceMetaUri: sourceMetaUrl,
      sourceOwnerUri: sourceOwnerUrl,
      destinationMetaUri: destinationMetaUrl,
      destinationOwnerUri: destinationOwnerUrl,
      content: sourceContent,
    });
    if (!patch) return false;
    const written = await this.send({
      url: destinationMetaUrl,
      method: 'PATCH',
      headers: { 'Content-Type': 'application/sparql-update' },
      body: patch,
      signal,
    });
    this.requireSuccess(written);
    return true;
  }

  private async rollbackNativeTransfer(
    method: 'COPY' | 'MOVE',
    sourceUrl: string,
    destinationUrl: string,
    copiedMetaSidecar: boolean,
  ): Promise<void> {
    await this.deleteUrl(
      filesAppMetaResourceUri(destinationUrl),
      undefined,
      undefined,
      true,
    ).catch(() => undefined);
    if (method === 'COPY') {
      await this.deleteUrl(destinationUrl, undefined, undefined, true).catch(() => undefined);
      return;
    }
    const restored = await this.send({
      url: destinationUrl,
      method: 'MOVE',
      headers: { Destination: sourceUrl, Overwrite: 'F' },
    }).catch(() => undefined);
    if (!restored || !isSuccess(restored.status)) return;
    if (copiedMetaSidecar) {
      await this.deleteUrl(
        filesAppMetaResourceUri(destinationUrl),
        undefined,
        undefined,
        true,
      ).catch(() => undefined);
    }
  }

  private async cleanupTransferDestination(
    destinationUrl: string,
    copiedMetaSidecar: boolean,
    destinationETag?: string,
  ): Promise<void> {
    if (copiedMetaSidecar) {
      await this.deleteUrl(
        filesAppMetaResourceUri(destinationUrl),
        undefined,
        undefined,
        true,
      ).catch(() => undefined);
    }
    await this.deleteUrl(
      destinationUrl,
      undefined,
      destinationETag,
      true,
    ).catch(() => undefined);
  }

  private async restoreFallbackMoveSource(
    sourceUrl: string,
    localUri: string,
    mimeType: string,
    entry: PodFileEntry,
  ): Promise<void> {
    const restored = await this.transfer.upload({
      requestId: this.requestIdFactory(),
      podRootUrl: this.podRootUrl,
      url: sourceUrl,
      candidate: {
        localUri,
        name: entry.name,
        mimeType,
        byteCount: entry.metadata?.byteCount,
      },
      headers: {
        'Content-Type': mimeType,
        'If-None-Match': '*',
      },
    }).catch(() => undefined);
    if (!restored || !isSuccess(restored.status)) {
      // The original partial-failure error remains authoritative. The caller's
      // retry UI exposes the unresolved state without claiming atomicity.
    }
  }

  private async deleteUrl(
    url: string,
    signal: AbortSignal | undefined,
    knownETag: string | undefined,
    ignoreMissing: boolean,
  ): Promise<void> {
    this.validateUrl(url);
    let etag = knownETag;
    if (!etag) {
      const head = await this.send({ url, method: 'HEAD', signal });
      if (head.status === 404 && ignoreMissing) {
        return;
      }
      this.requireSuccess(head);
      etag = responseHeader(head, 'ETag');
    }

    const response = await this.send({
      url,
      method: 'DELETE',
      headers: etag ? { 'If-Match': etag } : undefined,
      signal,
    });
    if (response.status === 404 && ignoreMissing) {
      return;
    }
    this.requireSuccess(response);
  }

  private async send(
    request: Parameters<FilePodTransport['send']>[0],
  ): Promise<FilePodResponse> {
    throwIfAborted(request.signal);
    this.validateUrl(request.url);
    const destination = request.headers?.Destination;
    if (destination) {
      this.validateUrl(destination);
    }
    try {
      return await this.transport.send(request);
    } catch (error) {
      throw mapPodFileError(error);
    }
  }

  private requireSuccess(response: FilePodResponse): void {
    if (!isSuccess(response.status)) {
      throw podFileErrorForStatus(response.status, response.body);
    }
  }

  private validatedContainer(url: string): string {
    const container = asContainerUrl(url);
    this.validateUrl(container);
    return container;
  }

  private validateUrl(url: string): void {
    assertUrlWithinPod(url, this.podRootUrl);
  }

  private contains(url: string): boolean {
    try {
      this.validateUrl(url);
      return true;
    } catch {
      return false;
    }
  }

  private isEqualOrDescendant(candidate: string, root: string): boolean {
    try {
      const normalizedRoot = asContainerUrl(root);
      assertUrlWithinPod(candidate, normalizedRoot);
      return true;
    } catch {
      return false;
    }
  }

  private async bestEffortRemove(localUri: string): Promise<void> {
    await this.transfer.removeTemporaryFile(localUri).catch(() => undefined);
  }
}

function containedResourcesQuery(containerUrl: string): string {
  if (containerUrl.includes('>')) {
    throw new PodFileError('outsidePod');
  }
  return `
SELECT DISTINCT ?resource
WHERE {
  <${containerUrl}> <${LDP_CONTAINS}> ?resource .
}
ORDER BY STR(?resource)
`.trim();
}

function parseBindings(body?: string): SPARQLBinding[] {
  try {
    const parsed = JSON.parse(body ?? '') as {
      results?: { bindings?: unknown };
    };
    if (!Array.isArray(parsed.results?.bindings)) {
      throw new Error(podFileErrorCopy.missingSPARQLBindings);
    }
    return parsed.results.bindings as SPARQLBinding[];
  } catch (error) {
    throw new PodFileError(
      'unsupportedProvider',
      undefined,
      undefined,
      undefined,
      { cause: error },
    );
  }
}

interface SPARQLBinding {
  resource?: {
    type?: string;
    value?: unknown;
  };
}

function entryForUrl(
  url: string,
  metadata: PodFileMetadata | undefined,
  podRootUrl: string,
): PodFileEntry {
  const kind = isContainerUrl(url) ? 'container' : 'resource';
  const semanticKind = classifyFileSemanticKind({
    uri: url,
    kind,
    podRootUri: podRootUrl,
    mimeType: metadata?.mimeType,
  });
  return {
    id: url,
    url,
    name: fileNameFromUrl(url),
    kind,
    semanticKind,
    openMode: resolveFilesOpenMode({
      kind,
      semanticKind,
      mimeType: metadata?.mimeType,
    }),
    tags: [],
    metadata,
  };
}

function metadataFromResponse(
  response: FilePodResponse,
  fallback: PodFileMetadata = {},
): PodFileMetadata {
  const contentLength = responseHeader(response, 'Content-Length');
  const parsedLength =
    contentLength !== undefined && /^\d+$/u.test(contentLength)
      ? Number(contentLength)
      : undefined;
  const lastModified = responseHeader(response, 'Last-Modified');
  const parsedModified = lastModified ? new Date(lastModified) : undefined;
  return {
    mimeType:
      normalizeMimeType(responseHeader(response, 'Content-Type')) ??
      fallback.mimeType,
    byteCount:
      parsedLength !== undefined && Number.isSafeInteger(parsedLength)
        ? parsedLength
        : fallback.byteCount,
    modifiedAt:
      parsedModified && !Number.isNaN(parsedModified.getTime())
        ? parsedModified
        : fallback.modifiedAt,
    etag: responseHeader(response, 'ETag') ?? fallback.etag,
  };
}

function normalizeMimeType(value?: string): string | undefined {
  const normalized = value?.split(';', 1)[0].trim().toLowerCase();
  return normalized || undefined;
}

function validateJSONIfNeeded(
  url: string,
  mimeType: string,
  contents: string,
): void {
  const normalizedMimeType = normalizeMimeType(mimeType);
  const extensionKind = classifyFileContent({ url });
  if (
    normalizedMimeType !== 'application/json' &&
    extensionKind !== 'json'
  ) {
    return;
  }
  try {
    JSON.parse(contents);
  } catch (error) {
    throw new PodFileError('invalidJSON', undefined, undefined, undefined, {
      cause: error,
    });
  }
}

function isReadableTextKind(
  kind: ReturnType<typeof classifyFileContent>,
): boolean {
  return (
    kind === 'text' || kind === 'markdown' || kind === 'json' || kind === 'rdf'
  );
}

function parentContainerUrl(url: string): string {
  const parsed = new URL(url);
  const path = parsed.pathname.replace(/\/+$/u, '');
  const slash = path.lastIndexOf('/');
  return new URL(path.slice(0, slash + 1), parsed.origin).toString();
}

function isSuccess(status: number): boolean {
  return status >= 200 && status < 300;
}

function throwIfAborted(signal?: AbortSignal): void {
  if (signal?.aborted) {
    throw new PodFileError('cancelled');
  }
}

function snapshotProgress(progress: TransferProgress): TransferProgress {
  return {
    ...progress,
    failures: [...progress.failures],
  };
}

function validByteCount(value?: number): number | undefined {
  return value !== undefined &&
    Number.isSafeInteger(value) &&
    value >= 0
    ? value
    : undefined;
}

function aggregateKnownBytes(
  byteCounts: readonly (number | undefined)[],
): number | undefined {
  if (byteCounts.some(byteCount => byteCount === undefined)) {
    return undefined;
  }
  return byteCounts.reduce<number>(
    (total, byteCount) => total + (byteCount ?? 0),
    0,
  );
}

function updateAggregateByteProgress(
  progress: TransferProgress,
  transferredByCandidate: readonly number[],
  candidateTotals: readonly (number | undefined)[],
): void {
  progress.transferredBytes = transferredByCandidate.reduce(
    (total, byteCount) => total + byteCount,
    0,
  );
  progress.totalBytes = aggregateKnownBytes(candidateTotals);
}

function defaultRequestId(): string {
  return `files-${Date.now()}-${Math.random().toString(36).slice(2)}`;
}

function utf8ByteLength(value: string): number {
  let bytes = 0;
  for (let index = 0; index < value.length; index += 1) {
    const codePoint = value.codePointAt(index);
    if (codePoint === undefined) {
      continue;
    }
    if (codePoint <= 0x7f) {
      bytes += 1;
    } else if (codePoint <= 0x7ff) {
      bytes += 2;
    } else if (codePoint <= 0xffff) {
      bytes += 3;
    } else {
      bytes += 4;
      index += 1;
    }
  }
  return bytes;
}
