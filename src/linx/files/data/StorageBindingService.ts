import {
  extractFilesStorageUrisFromProfile,
  selectFilesStorageBinding,
  type FilesStorageBindingSource,
} from '../contract';
import { LinxAppError, LinxHTTPError } from '../../errors';
import type { LinxAuthSession, TokenProvider } from '../../types';

export interface ResolvedStorageSession {
  storageCandidates: string[];
  selectedPodRootUri?: string;
  storageBindingSource?: FilesStorageBindingSource;
}

export class StorageBindingService {
  constructor(private readonly tokenProvider: TokenProvider) {}

  async discover(
    session: LinxAuthSession,
    selectedPodRootUri = session.selectedPodRootUri,
  ): Promise<ResolvedStorageSession> {
    const profile = await this.readProfile(session.webId, false);
    const storageCandidates = extractFilesStorageUrisFromProfile(
      profile,
      session.webId,
    );
    const result = selectFilesStorageBinding({
      solidStorageUris: storageCandidates,
      selectedPodRootUri,
      selectedByServiceProvider:
        session.storageBindingSource === 'service-provider-selection',
    });
    if (result.ok) {
      return {
        storageCandidates,
        selectedPodRootUri: result.binding.rootUri,
        storageBindingSource: result.binding.source,
      };
    }
    if (result.code === 'invalid-storage-binding') {
      return { storageCandidates };
    }
    return { storageCandidates };
  }

  select(
    session: LinxAuthSession,
    selectedPodRootUri: string,
  ): ResolvedStorageSession {
    const result = selectFilesStorageBinding({
      solidStorageUris: session.storageCandidates ?? [],
      selectedPodRootUri,
      selectedByServiceProvider: true,
    });
    if (!result.ok) {
      throw new LinxAppError('所选存储空间不在当前 WebID 的 storage 绑定中。');
    }
    return {
      storageCandidates: [...(session.storageCandidates ?? [])],
      selectedPodRootUri: result.binding.rootUri,
      storageBindingSource: result.binding.source,
    };
  }

  private async readProfile(webId: string, retried: boolean): Promise<string> {
    const profileUrl = webId.split('#', 1)[0];
    const token = await this.tokenProvider.getAccessToken(retried);
    const request = {
      method: 'GET',
      redirect: 'manual',
      headers: {
        Accept: 'text/turtle, application/n-triples;q=0.9, application/ld+json;q=0.8',
        Authorization: `Bearer ${token}`,
      },
    } as const;
    const response = await fetch(profileUrl, request as RequestInit);
    if (response.status === 401 && !retried) {
      return this.readProfile(webId, true);
    }
    if (response.status === 401) {
      await this.tokenProvider.expireSession();
    }
    if (!response.ok) {
      const detail = await response.text().catch(() => response.statusText);
      throw new LinxHTTPError(
        `读取 WebID storage 绑定失败 (${response.status})。`,
        response.status,
        detail,
      );
    }
    if (response.redirected || (response.status >= 300 && response.status < 400)) {
      throw new LinxAppError('WebID profile 重定向已被拒绝。');
    }
    return response.text();
  }
}
