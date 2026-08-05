import type { UploadCandidate } from '../domain';

export type FilePodHTTPMethod =
  | 'GET'
  | 'HEAD'
  | 'POST'
  | 'PUT'
  | 'PATCH'
  | 'DELETE'
  | 'MKCOL'
  | 'COPY'
  | 'MOVE';

export interface FilePodRequest {
  url: string;
  method: FilePodHTTPMethod;
  headers?: Readonly<Record<string, string>>;
  body?: string;
  signal?: AbortSignal;
}

export interface FilePodResponse {
  status: number;
  statusText?: string;
  headers?: Readonly<Record<string, string>>;
  body?: string;
  bodyBytes?: Uint8Array;
}

export interface FilePodTransport {
  send(request: FilePodRequest): Promise<FilePodResponse>;
}

export interface PodFileTransferProgressEvent {
  requestId: string;
  transferredBytes: number;
  totalBytes?: number;
}

export interface PodFileDownloadRequest {
  requestId: string;
  podRootUrl: string;
  url: string;
  suggestedName: string;
  headers?: Readonly<Record<string, string>>;
  signal?: AbortSignal;
}

export interface PodFileUploadRequest {
  requestId: string;
  podRootUrl: string;
  url: string;
  candidate: UploadCandidate;
  headers?: Readonly<Record<string, string>>;
  signal?: AbortSignal;
}

export interface PodFileDownloadResult extends FilePodResponse {
  localUri: string;
}

export type PodFileUploadResult = FilePodResponse;

export interface PodFileTransfer {
  download(request: PodFileDownloadRequest): Promise<PodFileDownloadResult>;
  upload(request: PodFileUploadRequest): Promise<PodFileUploadResult>;
  cancel(requestId: string): Promise<void>;
  removeTemporaryFile(localUri: string): Promise<void>;
  clearTemporaryFiles(): Promise<void>;
  subscribeProgress(
    listener: (event: PodFileTransferProgressEvent) => void,
  ): () => void;
}

export function responseHeader(
  response: Pick<FilePodResponse, 'headers'>,
  name: string,
): string | undefined {
  const expected = name.toLowerCase();
  const entry = Object.entries(response.headers ?? {}).find(
    ([key]) => key.toLowerCase() === expected,
  );
  return entry?.[1];
}
