import type { TokenProvider } from '../../types';
import { PodClient } from '../../pod/client';
import { assertPodScopedUrl } from '../../pod/urlSecurity';
import { podFileErrorCopy } from '../copy';
import { PodFileError, asContainerUrl } from '../domain';
import { podFileTransfer } from '../native/PodFileTransfer';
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
} from './transport';

function headersToRecord(
  headers: ReadonlyArray<{ name: string; value: string }>,
): Record<string, string> {
  return Object.fromEntries(headers.map(header => [header.name, header.value]));
}

function requestHeaders(
  headers: Readonly<Record<string, string>> | undefined,
  accessToken: string,
): Array<{ name: string; value: string }> {
  const values = Object.entries(headers ?? {});
  if (values.some(([name]) => name.toLowerCase() === 'authorization')) {
    throw new PodFileError('outsidePod');
  }
  return [
    ...values.map(([name, value]) => ({ name, value })),
    { name: 'Authorization', value: `Bearer ${accessToken}` },
  ];
}

function assertMatchingRoot(candidate: string, configuredRoot: string): void {
  const normalized = asContainerUrl(candidate);
  if (normalized !== configuredRoot) {
    throw new PodFileError('outsidePod');
  }
}

export class AuthenticatedFilePodTransport implements FilePodTransport {
  private readonly podRootUrl: string;

  constructor(
    private readonly client: PodClient,
    podRootUrl: string,
  ) {
    this.podRootUrl = asContainerUrl(podRootUrl);
  }

  async send(request: FilePodRequest): Promise<FilePodResponse> {
    const response = await this.client.request(
      request.url,
      {
        method: request.method,
        headers: request.headers,
        body: request.body,
        signal: request.signal,
      },
      { podRoot: this.podRootUrl },
    );
    const headers: Record<string, string> = {};
    response.headers.forEach((value, name) => {
      headers[name] = value;
    });
    const hasBody = request.method !== 'HEAD';
    const bodyBytes =
      hasBody && request.method === 'GET'
        ? new Uint8Array(await response.arrayBuffer())
        : undefined;
    return {
      status: response.status,
      statusText: response.statusText,
      headers,
      bodyBytes,
      body:
        hasBody && !bodyBytes
          ? await response.text().catch(() => '')
          : undefined,
    };
  }
}

export class AuthenticatedPodFileTransfer implements PodFileTransfer {
  private readonly podRootUrl: string;

  constructor(
    private readonly tokenProvider: TokenProvider,
    podRootUrl: string,
  ) {
    this.podRootUrl = asContainerUrl(podRootUrl);
  }

  download(
    request: PodFileDownloadRequest,
  ): Promise<PodFileDownloadResult> {
    return this.downloadAttempt(request, false);
  }

  upload(request: PodFileUploadRequest): Promise<PodFileUploadResult> {
    return this.uploadAttempt(request, false);
  }

  async cancel(requestId: string): Promise<void> {
    podFileTransfer.cancel(requestId);
  }

  async removeTemporaryFile(localUri: string): Promise<void> {
    await podFileTransfer.removeTemporaryFile(localUri);
  }

  async clearTemporaryFiles(): Promise<void> {
    await podFileTransfer.clearTemporaryFiles();
  }

  subscribeProgress(
    listener: (event: PodFileTransferProgressEvent) => void,
  ): () => void {
    const subscription = podFileTransfer.onProgress(event => {
      listener({
        requestId: event.requestId,
        transferredBytes: event.bytesTransferred,
        totalBytes:
          event.totalBytes >= 0 ? event.totalBytes : undefined,
      });
    });
    return () => subscription.remove();
  }

  private async downloadAttempt(
    request: PodFileDownloadRequest,
    retried: boolean,
  ): Promise<PodFileDownloadResult> {
    this.validateRequest(request);
    throwIfAborted(request.signal);
    const token = await this.tokenProvider.getAccessToken(retried);
    const removeAbortListener = this.cancelOnAbort(
      request.requestId,
      request.signal,
    );
    try {
      const result = await podFileTransfer.download({
        requestId: request.requestId,
        podRoot: this.podRootUrl,
        url: request.url,
        headers: requestHeaders(request.headers, token),
        suggestedFileName: request.suggestedName,
        timeoutMs: 3_600_000,
      });
      if (result.status === 401 && !retried) {
        if (result.localUri) {
          await podFileTransfer
            .removeTemporaryFile(result.localUri)
            .catch(() => undefined);
        }
        return this.downloadAttempt(request, true);
      }
      if (result.status === 401) {
        await this.tokenProvider.expireSession();
      }
      if (result.status >= 200 && result.status < 300 && !result.localUri) {
        throw new Error(podFileErrorCopy.missingNativeDownload);
      }
      return {
        status: result.status,
        headers: headersToRecord(result.headers),
        localUri: result.localUri ?? '',
      };
    } catch (error) {
      if (request.signal?.aborted) {
        throw new PodFileError('cancelled');
      }
      throw error;
    } finally {
      removeAbortListener();
    }
  }

  private async uploadAttempt(
    request: PodFileUploadRequest,
    retried: boolean,
  ): Promise<PodFileUploadResult> {
    this.validateRequest(request);
    throwIfAborted(request.signal);
    const token = await this.tokenProvider.getAccessToken(retried);
    const removeAbortListener = this.cancelOnAbort(
      request.requestId,
      request.signal,
    );
    try {
      const result = await podFileTransfer.upload({
        requestId: request.requestId,
        podRoot: this.podRootUrl,
        url: request.url,
        headers: requestHeaders(request.headers, token),
        localUri: request.candidate.localUri,
        timeoutMs: 3_600_000,
      });
      if (result.status === 401 && !retried) {
        return this.uploadAttempt(request, true);
      }
      if (result.status === 401) {
        await this.tokenProvider.expireSession();
      }
      return {
        status: result.status,
        headers: headersToRecord(result.headers),
      };
    } catch (error) {
      if (request.signal?.aborted) {
        throw new PodFileError('cancelled');
      }
      throw error;
    } finally {
      removeAbortListener();
    }
  }

  private validateRequest(
    request: Pick<
      PodFileDownloadRequest,
      'podRootUrl' | 'url' | 'headers'
    >,
  ): void {
    assertMatchingRoot(request.podRootUrl, this.podRootUrl);
    assertPodScopedUrl(request.url, this.podRootUrl);
    for (const [name, value] of Object.entries(request.headers ?? {})) {
      if (name.toLowerCase() === 'destination') {
        assertPodScopedUrl(value, this.podRootUrl);
      }
    }
  }

  private cancelOnAbort(
    requestId: string,
    signal?: AbortSignal,
  ): () => void {
    if (!signal) {
      return () => undefined;
    }
    const cancel = () => podFileTransfer.cancel(requestId);
    signal.addEventListener('abort', cancel, { once: true });
    return () => signal.removeEventListener('abort', cancel);
  }
}

function throwIfAborted(signal?: AbortSignal): void {
  if (signal?.aborted) {
    throw new PodFileError('cancelled');
  }
}
