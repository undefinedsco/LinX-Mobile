import NativePodFileTransfer, {
  type DownloadRequest,
  type DirectoryUploadEntry,
  type TransferProgressEvent,
  type TransferResult,
  type TemporaryFileInspection,
  type UploadRequest,
} from './NativePodFileTransfer';
import { podFileErrorCopy } from '../copy';
import { assertPodScopedUrl } from './urlSecurity';

export type {
  DownloadRequest,
  TransferHeader,
  TransferProgressEvent,
  TransferResult,
  UploadRequest,
  DirectoryUploadEntry,
  TemporaryFileInspection,
} from './NativePodFileTransfer';

function validateRequestId(requestId: string): void {
  if (!/^[A-Za-z0-9._-]{1,128}$/.test(requestId)) {
    throw new Error(podFileErrorCopy.invalidTransferRequestId);
  }
}

function validateTimeout(timeoutMs: number): void {
  if (!Number.isFinite(timeoutMs) || timeoutMs < 1_000 || timeoutMs > 3_600_000) {
    throw new Error(podFileErrorCopy.invalidTransferTimeout);
  }
}

function validateHeaders(
  headers: ReadonlyArray<{name: string; value: string}>,
): void {
  for (const header of headers) {
    if (
      !/^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$/.test(header.name) ||
      /[\r\n]/.test(header.value)
    ) {
      throw new Error(podFileErrorCopy.invalidTransferHeader);
    }
  }
}

function validateCommonRequest(
  request: Pick<
    DownloadRequest,
    'requestId' | 'url' | 'podRoot' | 'headers' | 'timeoutMs'
  >,
): void {
  validateRequestId(request.requestId);
  validateTimeout(request.timeoutMs);
  validateHeaders(request.headers);
  assertPodScopedUrl(request.url, request.podRoot);
  for (const header of request.headers) {
    if (header.name.toLowerCase() === 'destination') {
      assertPodScopedUrl(header.value, request.podRoot);
    }
  }
}

export const podFileTransfer = {
  download(request: DownloadRequest): Promise<TransferResult> {
    validateCommonRequest(request);
    if (
      !request.suggestedFileName ||
      request.suggestedFileName === '.' ||
      request.suggestedFileName === '..' ||
      /[/\\\0]/.test(request.suggestedFileName)
    ) {
      throw new Error(podFileErrorCopy.invalidSuggestedFileName);
    }
    return NativePodFileTransfer.download(request);
  },

  upload(request: UploadRequest): Promise<TransferResult> {
    validateCommonRequest(request);
    if (!request.localUri) {
      throw new Error(podFileErrorCopy.missingUploadURI);
    }
    return NativePodFileTransfer.upload(request);
  },

  cancel(requestId: string): void {
    validateRequestId(requestId);
    NativePodFileTransfer.cancel(requestId);
  },

  removeTemporaryFile(localUri: string): Promise<boolean> {
    return NativePodFileTransfer.removeTemporaryFile(localUri);
  },

  inspectTemporaryFile(
    localUri: string,
    maxTextBytes: number,
  ): Promise<TemporaryFileInspection> {
    if (!localUri || !Number.isFinite(maxTextBytes) || maxTextBytes < 0 || maxTextBytes > 10 * 1024 * 1024) {
      throw new Error('Temporary file inspection is invalid.');
    }
    return NativePodFileTransfer.inspectTemporaryFile(localUri, maxTextBytes);
  },

  downloadExternalSource(input: {
    requestId: string;
    url: string;
    suggestedFileName: string;
    timeoutMs: number;
  }): Promise<TransferResult> {
    let source: URL;
    try {
      source = new URL(input.url);
    } catch {
      throw new Error('Source URL is invalid.');
    }
    if (
      (source.protocol !== 'https:' && source.protocol !== 'http:') ||
      source.username ||
      source.password ||
      source.hash
    ) {
      throw new Error('Source URL must be HTTP or HTTPS without credentials or a fragment.');
    }
    const scopedParent = new URL('.', source);
    return this.download({
      ...input,
      podRoot: scopedParent.href,
      headers: [
        {name: 'Accept', value: 'text/html, text/*;q=0.9, application/pdf;q=0.8, application/octet-stream;q=0.1'},
        {name: 'Cache-Control', value: 'no-store'},
      ],
    });
  },

  clearTemporaryFiles(): Promise<number> {
    return NativePodFileTransfer.clearTemporaryFiles();
  },

  async enumerateDirectory(directoryUri: string): Promise<DirectoryUploadEntry[]> {
    if (!directoryUri) throw new Error('Directory URI is required.');
    const entries = await NativePodFileTransfer.enumerateDirectory(directoryUri);
    return entries.map(entry => {
      const segments = entry.relativePath.split('/');
      if (
        segments.length === 0 ||
        segments.some(segment => !segment || segment === '.' || segment === '..' || /[\\\0]/.test(segment)) ||
        segments.at(-1) !== entry.name
      ) {
        throw new Error('Directory entry contains an invalid relative path.');
      }
      return { ...entry };
    });
  },

  onProgress(
    listener: (event: TransferProgressEvent) => void,
  ): {remove: () => void} {
    return NativePodFileTransfer.onTransferProgress(listener);
  },
};
