import {
  errorCodes as pickerErrorCodes,
  isErrorWithCode as isPickerError,
  pick,
  pickDirectory,
  releaseSecureAccess,
  saveDocuments,
} from '@react-native-documents/picker';
import { viewDocument } from '@react-native-documents/viewer';
import { Platform } from 'react-native';
import { filesCopy, podFileErrorCopy } from '../copy';
import type { PodFileEntry, UploadCandidate } from '../domain/types';
import { podFileTransfer } from '../native/PodFileTransfer';

export class DocumentActionCancelledError extends Error {
  constructor() {
    super(podFileErrorCopy.documentActionCancelled);
    this.name = 'DocumentActionCancelledError';
  }
}

function isCancelled(error: unknown): boolean {
  return (
    isPickerError(error) &&
    error.code === pickerErrorCodes.OPERATION_CANCELED
  );
}

function fallbackName(uri: string): string {
  const tail = uri.split('/').pop()?.split('?')[0];
  if (!tail) {
    return filesCopy.unnamedUpload;
  }
  try {
    return decodeURIComponent(tail);
  } catch {
    return tail;
  }
}

export async function pickUploadCandidates(): Promise<UploadCandidate[]> {
  try {
    const documents = await pick({
      mode: 'import',
      allowMultiSelection: true,
      allowVirtualFiles: false,
      presentationStyle: 'pageSheet',
    });
    return documents.map(document => {
      if (document.error) {
        throw new Error(document.error);
      }
      if (document.isVirtual) {
        throw new Error(podFileErrorCopy.virtualFileUpload);
      }
      return {
        localUri: document.uri,
        name: document.name ?? fallbackName(document.uri),
        mimeType: document.type ?? undefined,
        byteCount: document.size ?? undefined,
      };
    });
  } catch (error) {
    if (isCancelled(error)) {
      throw new DocumentActionCancelledError();
    }
    throw error;
  }
}

export async function pickUploadDirectoryCandidates(): Promise<UploadCandidate[]> {
  try {
    const directory = await pickDirectory({
      presentationStyle: 'pageSheet',
      requestLongTermAccess: false,
    });
    const entries = await podFileTransfer.enumerateDirectory(directory.uri);
    return entries.map(entry => ({
      localUri: entry.localUri,
      name: entry.name,
      relativePath: entry.relativePath,
      accessScopeUri: directory.uri,
      mimeType: entry.mimeType,
      byteCount: entry.byteCount,
    }));
  } catch (error) {
    if (isCancelled(error)) throw new DocumentActionCancelledError();
    throw error;
  }
}

export async function releaseUploadCandidateAccess(
  candidates: readonly UploadCandidate[],
): Promise<void> {
  const scopes = Array.from(new Set(candidates
    .map(candidate => candidate.accessScopeUri)
    .filter((value): value is string => Boolean(value))));
  if (Platform.OS === 'ios' && scopes.length > 0) await releaseSecureAccess(scopes);
}

export async function previewCachedFile(
  localUri: string,
  entry: PodFileEntry,
): Promise<void> {
  await viewDocument({
    uri: localUri,
    mimeType: entry.metadata?.mimeType,
    headerTitle: entry.name,
    grantPermissions: 'read',
    presentationStyle: 'pageSheet',
  });
}

export async function exportCachedFile(
  localUri: string,
  entry: PodFileEntry,
): Promise<void> {
  try {
    await saveDocuments({
      sourceUris: [localUri],
      mimeType: entry.metadata?.mimeType,
      fileName: entry.name,
      copy: true,
    });
  } catch (error) {
    if (isCancelled(error)) {
      throw new DocumentActionCancelledError();
    }
    throw error;
  }
}
