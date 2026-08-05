import type {TurboModule} from 'react-native';
import {TurboModuleRegistry} from 'react-native';
import type {CodegenTypes} from 'react-native';

export type TransferHeader = {
  name: string;
  value: string;
};

export type DownloadRequest = {
  requestId: string;
  url: string;
  podRoot: string;
  headers: ReadonlyArray<TransferHeader>;
  suggestedFileName: string;
  timeoutMs: number;
};

export type UploadRequest = {
  requestId: string;
  url: string;
  podRoot: string;
  headers: ReadonlyArray<TransferHeader>;
  localUri: string;
  timeoutMs: number;
};

export type TransferResult = {
  status: number;
  headers: ReadonlyArray<TransferHeader>;
  finalUrl: string;
  localUri?: string;
  bytesTransferred: number;
};

export type TransferProgressEvent = {
  requestId: string;
  bytesTransferred: number;
  totalBytes: number;
};

export type TemporaryFileInspection = {
  sourceHash: string;
  byteCount: number;
  text?: string;
};

export type DirectoryUploadEntry = {
  localUri: string;
  relativePath: string;
  name: string;
  mimeType?: string;
  byteCount?: number;
};

export interface Spec extends TurboModule {
  download(request: DownloadRequest): Promise<TransferResult>;
  upload(request: UploadRequest): Promise<TransferResult>;
  cancel(requestId: string): void;
  removeTemporaryFile(localUri: string): Promise<boolean>;
  inspectTemporaryFile(
    localUri: string,
    maxTextBytes: number,
  ): Promise<TemporaryFileInspection>;
  clearTemporaryFiles(): Promise<number>;
  enumerateDirectory(directoryUri: string): Promise<ReadonlyArray<DirectoryUploadEntry>>;

  readonly onTransferProgress: CodegenTypes.EventEmitter<TransferProgressEvent>;
}

export default TurboModuleRegistry.getEnforcing<Spec>('PodFileTransfer');
