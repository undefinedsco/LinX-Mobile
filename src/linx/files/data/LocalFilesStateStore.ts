import AsyncStorage from '@react-native-async-storage/async-storage';
import {
  createDefaultStructuredViewState,
  normalizeStructuredViewStateV1,
  restoreFilesSceneTarget,
  structuredViewStateStorageKey,
  type FilesSceneTarget,
  type StructuredViewStateV1,
} from '../contract';

export interface KeyValueStorage {
  getItem(key: string): Promise<string | null>;
  setItem(key: string, value: string): Promise<void>;
  removeItem(key: string): Promise<void>;
}

export class StructuredViewStateStore {
  constructor(private readonly storage: KeyValueStorage = AsyncStorage) {}

  async load(webId: string, documentUri: string): Promise<StructuredViewStateV1> {
    const key = structuredViewStateStorageKey(webId, documentUri);
    const value = await this.storage.getItem(key);
    if (!value) return createDefaultStructuredViewState(documentUri);
    try {
      return normalizeStructuredViewStateV1(JSON.parse(value), documentUri);
    } catch {
      return createDefaultStructuredViewState(documentUri);
    }
  }

  async save(webId: string, state: StructuredViewStateV1): Promise<void> {
    const normalized = normalizeStructuredViewStateV1(state, state.documentUri);
    await this.storage.setItem(
      structuredViewStateStorageKey(webId, state.documentUri),
      JSON.stringify(normalized),
    );
  }

  remove(webId: string, documentUri: string): Promise<void> {
    return this.storage.removeItem(structuredViewStateStorageKey(webId, documentUri));
  }
}

export class FilesSceneStore {
  constructor(private readonly storage: KeyValueStorage = AsyncStorage) {}

  async load(webId: string, fallbackContainerUri: string): Promise<FilesSceneTarget | null> {
    const value = await this.storage.getItem(sceneKey(webId));
    if (!value) return null;
    try {
      return restoreFilesSceneTarget(JSON.parse(value), fallbackContainerUri);
    } catch {
      return null;
    }
  }

  save(webId: string, target: FilesSceneTarget): Promise<void> {
    return this.storage.setItem(sceneKey(webId), JSON.stringify(target));
  }

  remove(webId: string): Promise<void> {
    return this.storage.removeItem(sceneKey(webId));
  }
}

function sceneKey(webId: string): string {
  return `linx.files.scene.v1.${encodeURIComponent(webId)}`;
}
