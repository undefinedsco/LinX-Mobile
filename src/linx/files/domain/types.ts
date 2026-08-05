import type { PodFileError } from './errors';
import type {
  FileEntryKind,
  FileEntrySemanticKind,
  FilesOpenMode,
} from '../contract';

export type PodFileKind = FileEntryKind;

export interface PodFileMetadata {
  mimeType?: string;
  byteCount?: number;
  modifiedAt?: Date;
  etag?: string;
}

export interface PodFileEntry {
  id: string;
  url: string;
  name: string;
  kind: PodFileKind;
  semanticKind?: FileEntrySemanticKind;
  openMode?: FilesOpenMode;
  tags?: string[];
  metadata?: PodFileMetadata;
  metadataWarning?: PodFileError;
}

export interface PodTextDocument {
  url: string;
  content: string;
  mimeType: string;
  etag: string;
  byteCount: number;
  readOnly: boolean;
}

export interface UploadCandidate {
  localUri: string;
  name: string;
  /** Path relative to the chosen directory root, including its root folder. */
  relativePath?: string;
  /** Security-scoped directory URI that must be released after the batch. */
  accessScopeUri?: string;
  mimeType?: string;
  byteCount?: number;
}

export type FilesSortField = 'name' | 'type' | 'size' | 'modifiedAt';
export type FilesSortDirection = 'ascending' | 'descending';

export interface FilesSort {
  field: FilesSortField;
  direction: FilesSortDirection;
}

export interface TransferFailure {
  candidate: UploadCandidate;
  error: PodFileError;
}

export interface TransferProgress {
  totalCount: number;
  completedCount: number;
  succeededCount: number;
  failures: TransferFailure[];
  /** Bytes reported by the native transfer requests in this batch. */
  transferredBytes?: number;
  /**
   * Aggregate byte total when every candidate's size is known. It remains
   * undefined for an indeterminate batch.
   */
  totalBytes?: number;
}

export interface FileOperationOptions {
  signal?: AbortSignal;
}

export const DEFAULT_FILES_SORT: FilesSort = {
  field: 'name',
  direction: 'ascending',
};
