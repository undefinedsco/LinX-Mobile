import {
  type AuthenticatedStorageIdentity,
  FILES_CONTRACT_VERSION,
  normalizeFilesContainerUri,
  selectFilesStorageBinding,
} from '@undefineds.co/models/files';
import type { LinxAuthSession } from '../types';

export * from '@undefineds.co/models/files';

export function storageIdentityForSession(
  session: LinxAuthSession,
): AuthenticatedStorageIdentity {
  const selectedPodRootUri = session.selectedPodRootUri
    ? normalizeFilesContainerUri(session.selectedPodRootUri)
    : null;
  if (!selectedPodRootUri) {
    throw new Error('请选择存储空间。');
  }
  const selection = selectFilesStorageBinding({
    solidStorageUris: session.storageCandidates ?? [],
    selectedPodRootUri,
    selectedByServiceProvider:
      session.storageBindingSource === 'service-provider-selection',
  });
  if (!selection.ok) {
    throw new Error(
      selection.code === 'storage-selection-required'
        ? '请选择存储空间。'
        : '当前存储空间绑定已失效，请重新选择。',
    );
  }
  return {
    contractVersion: FILES_CONTRACT_VERSION,
    webId: session.webId,
    issuer: session.issuerUrl,
    selectedPodRootUri,
    storageBinding: selection.binding,
  };
}
