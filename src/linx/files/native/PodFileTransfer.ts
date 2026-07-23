import NativePodFileTransfer, {
  type DownloadRequest,
  type TransferProgressEvent,
  type TransferResult,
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

  clearTemporaryFiles(): Promise<number> {
    return NativePodFileTransfer.clearTemporaryFiles();
  },

  onProgress(
    listener: (event: TransferProgressEvent) => void,
  ): {remove: () => void} {
    return NativePodFileTransfer.onTransferProgress(listener);
  },
};
