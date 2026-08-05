import {
  createFilesSceneTarget,
  filesDataResourceUri,
  filesFavoriteResourceUri,
  parseFilesFavoriteTurtle,
  renderFilesFavoriteTurtle,
  type FilesFavoriteTarget,
} from '../contract';
import type { PodClient } from '../../pod/client';
import type { PodFileEntry } from '../domain';
import type { PodFileRepositoryProviding } from './PodFileRepository';

export class FavoriteService {
  constructor(
    private readonly repository: PodFileRepositoryProviding,
    private readonly client: PodClient,
  ) {}

  async list(signal?: AbortSignal): Promise<FilesFavoriteTarget[]> {
    const containerUri = filesDataResourceUri(
      this.repository.podRootUrl,
      'favorites/',
    );
    try {
      const entries = await this.repository.listChildren(containerUri, { signal });
      const favorites = await Promise.all(
        entries
          .filter(entry => entry.kind === 'resource' && entry.name.startsWith('files-'))
          .map(async entry => {
            try {
              const document = await this.repository.readText(entry.url, { signal });
              return parseFilesFavoriteTurtle(document.content, entry.url);
            } catch {
              return null;
            }
          }),
      );
      return favorites
        .filter((value): value is FilesFavoriteTarget => value !== null)
        .sort((left, right) => right.createdAt.localeCompare(left.createdAt));
    } catch (error) {
      if (isMissing(error)) return [];
      throw error;
    }
  }

  async add(entry: PodFileEntry, containerUri: string): Promise<FilesFavoriteTarget> {
    await this.ensureContainers();
    const resourceUri = filesFavoriteResourceUri(
      this.repository.podRootUrl,
      entry.url,
    );
    const favorite: FilesFavoriteTarget = {
      contractVersion: 1,
      id: `${resourceUri}#favorite`,
      targetUri: entry.url,
      title: entry.name,
      scene: createFilesSceneTarget({
        resourceUri: entry.url,
        containerUri,
      }),
      createdAt: new Date().toISOString(),
    };
    const response = await this.client.request(
      resourceUri,
      {
        method: 'PUT',
        headers: {
          'Content-Type': 'text/turtle',
          'If-None-Match': '*',
        },
        body: renderFilesFavoriteTurtle(favorite),
      },
      { podRoot: this.repository.podRootUrl },
    );
    if (response.status === 412) {
      const document = await this.repository.readText(resourceUri);
      const existing = parseFilesFavoriteTurtle(document.content, resourceUri);
      if (existing?.targetUri === entry.url) return existing;
      throw new Error('收藏关系资源与当前文件不一致。');
    }
    if (!response.ok) {
      throw new Error(`收藏写入失败 (${response.status})。`);
    }
    return favorite;
  }

  async remove(targetUri: string): Promise<void> {
    const resourceUri = filesFavoriteResourceUri(
      this.repository.podRootUrl,
      targetUri,
    );
    const metadata = await this.repository
      .readMetadata(resourceUri)
      .catch(error => {
        if (isMissing(error)) return undefined;
        throw error;
      });
    if (!metadata) return;
    const response = await this.client.request(
      resourceUri,
      {
        method: 'DELETE',
        headers: metadata.etag ? { 'If-Match': metadata.etag } : undefined,
      },
      { podRoot: this.repository.podRootUrl },
    );
    if (!response.ok && response.status !== 404) {
      throw new Error(`取消收藏失败 (${response.status})。`);
    }
  }

  private async ensureContainers(): Promise<void> {
    for (const uri of [
      filesDataResourceUri(this.repository.podRootUrl, ''),
      filesDataResourceUri(this.repository.podRootUrl, 'favorites/'),
    ]) {
      const exists = await this.client.head(uri);
      if (!exists) await this.client.putContainer(uri);
    }
  }
}

function isMissing(error: unknown): boolean {
  if (typeof error !== 'object' || error === null) return false;
  if ('code' in error && String(error.code).toLowerCase() === 'missing') return true;
  return 'status' in error && error.status === 404;
}
