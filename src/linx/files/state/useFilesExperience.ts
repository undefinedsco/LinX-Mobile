import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
} from 'react';
import type { LinxAuthSession } from '../../types';
import {
  filesCopy,
  podFileErrorCopy,
  type FilesCreateKind,
  filesCreateDefaults,
} from '../copy';
import type { PodFileRepositoryProviding } from '../data/PodFileRepository';
import type {
  FilesSort,
  PodFileEntry,
  PodTextDocument,
  TransferProgress,
  UploadCandidate,
} from '../domain/types';
import {
  DEFAULT_FILES_SORT,
  isContainerEntry,
  mapPodFileError,
  PodFileError,
  sortPodFileEntries,
} from '../domain';

export type FilesLoadState = 'idle' | 'loading' | 'loaded' | 'error';
export type FilesOperation = 'create' | 'upload' | 'rename' | 'copy' | 'move' | 'delete' | 'save' | 'download';

/**
 * A structural slice keeps the feature controller mockable without exposing
 * transport details or requiring tests to construct the concrete repository.
 */
export type FilesRepository = PodFileRepositoryProviding;

export interface UseFilesExperienceOptions {
  repository: FilesRepository | null;
  session: LinxAuthSession | null;
  podRoot: string | null;
  onAuthExpired?(): void | Promise<void>;
}

export interface FilesExperienceState {
  podRoot: string | null;
  currentContainerUrl: string | null;
  containerStack: string[];
  entries: PodFileEntry[];
  visibleEntries: PodFileEntry[];
  loadState: FilesLoadState;
  isRefreshing: boolean;
  isEnrichingMetadata: boolean;
  searchText: string;
  sort: FilesSort;
  selectedUrls: ReadonlySet<string>;
  isSelectionMode: boolean;
  activeOperation: FilesOperation | null;
  uploadProgress: TransferProgress | null;
  errorMessage?: string;
  statusMessage?: string;
  setSearchText(value: string): void;
  setSort(value: FilesSort): void;
  refresh(): Promise<void>;
  retry(): Promise<void>;
  enterContainer(entry: PodFileEntry): void;
  goBack(): boolean;
  goToContainer(containerUrl: string): void;
  entryForUrl(url: string): PodFileEntry | undefined;
  toggleSelection(entry: PodFileEntry): void;
  selectAllVisible(): void;
  clearSelection(): void;
  clearMessage(): void;
  reset(): void;
  cancelOperation(): void;
  create(kind: FilesCreateKind, name: string, contents?: string): Promise<PodFileEntry>;
  upload(candidates: UploadCandidate[]): Promise<TransferProgress>;
  rename(entry: PodFileEntry, name: string): Promise<PodFileEntry>;
  copy(entries: PodFileEntry[], destinationContainerUrl: string): Promise<void>;
  move(entries: PodFileEntry[], destinationContainerUrl: string): Promise<void>;
  delete(entries: PodFileEntry[]): Promise<void>;
  readText(entry: PodFileEntry, signal?: AbortSignal): Promise<PodTextDocument>;
  saveText(document: PodTextDocument, contents: string): Promise<PodTextDocument>;
  downloadToCache(entry: PodFileEntry): Promise<string>;
  listFolders(containerUrl: string, signal?: AbortSignal): Promise<PodFileEntry[]>;
}

function entryUrl(entry: PodFileEntry): string {
  return entry.url;
}

function isContainer(entry: PodFileEntry): boolean {
  return isContainerEntry(entry);
}

function resolveErrorMessage(error: unknown): string {
  if (error instanceof Error && error.message) {
    return error.message;
  }
  return String(error);
}

function errorCode(error: unknown): string | undefined {
  if (typeof error !== 'object' || error === null || !('code' in error)) {
    return undefined;
  }
  return String(error.code).toLowerCase();
}

function isUnauthorized(error: unknown): boolean {
  const code = errorCode(error);
  return code === 'unauthorized' || code === 'authentication';
}

function mergeMetadata(
  entries: readonly PodFileEntry[],
  url: string,
  metadata?: PodFileEntry['metadata'],
  metadataWarning?: PodFileEntry['metadataWarning'],
): PodFileEntry[] {
  return entries.map(entry =>
    entryUrl(entry) === url
      ? { ...entry, metadata, metadataWarning }
      : entry,
  );
}

export function useFilesExperience({
  repository,
  session,
  podRoot,
  onAuthExpired,
}: UseFilesExperienceOptions): FilesExperienceState {
  const [containerStack, setContainerStack] = useState<string[]>([]);
  const [entries, setEntries] = useState<PodFileEntry[]>([]);
  const [loadState, setLoadState] = useState<FilesLoadState>('idle');
  const [isRefreshing, setIsRefreshing] = useState(false);
  const [isEnrichingMetadata, setIsEnrichingMetadata] = useState(false);
  const [searchText, setSearchText] = useState('');
  const [sort, setSort] = useState<FilesSort>(DEFAULT_FILES_SORT);
  const [selectedUrls, setSelectedUrls] = useState<Set<string>>(new Set());
  const [activeOperation, setActiveOperation] =
    useState<FilesOperation | null>(null);
  const [uploadProgress, setUploadProgress] =
    useState<TransferProgress | null>(null);
  const [errorMessage, setErrorMessage] = useState<string>();
  const [statusMessage, setStatusMessage] = useState<string>();

  const mountedRef = useRef(true);
  const loadGenerationRef = useRef(0);
  const loadAbortRef = useRef<AbortController | null>(null);
  const operationAbortRef = useRef<AbortController | null>(null);
  const stackRef = useRef<string[]>([]);
  const rootRef = useRef<string | null>(podRoot);

  const currentContainerUrl =
    containerStack[containerStack.length - 1] ?? null;

  useEffect(() => {
    stackRef.current = containerStack;
  }, [containerStack]);

  const cancelLoad = useCallback(() => {
    loadGenerationRef.current += 1;
    loadAbortRef.current?.abort();
    loadAbortRef.current = null;
  }, []);

  const cancelOperation = useCallback(() => {
    operationAbortRef.current?.abort();
    operationAbortRef.current = null;
    if (mountedRef.current) {
      setActiveOperation(null);
    }
  }, []);

  const reset = useCallback(() => {
    cancelLoad();
    cancelOperation();
    stackRef.current = [];
    setContainerStack([]);
    setEntries([]);
    setLoadState('idle');
    setIsRefreshing(false);
    setIsEnrichingMetadata(false);
    setSearchText('');
    setSort(DEFAULT_FILES_SORT);
    setSelectedUrls(new Set());
    setUploadProgress(null);
    setErrorMessage(undefined);
    setStatusMessage(undefined);
  }, [cancelLoad, cancelOperation]);

  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
      cancelLoad();
      operationAbortRef.current?.abort();
    };
  }, [cancelLoad]);

  useEffect(() => {
    rootRef.current = podRoot;
    cancelLoad();
    operationAbortRef.current?.abort();
    setEntries([]);
    setSelectedUrls(new Set());
    setSearchText('');
    setUploadProgress(null);
    setIsRefreshing(false);
    setIsEnrichingMetadata(false);
    setErrorMessage(undefined);
    setStatusMessage(undefined);

    if (!session || !repository || !podRoot) {
      stackRef.current = [];
      setContainerStack([]);
      setLoadState('idle');
      return;
    }

    stackRef.current = [podRoot];
    setContainerStack([podRoot]);
    setLoadState('loading');
  }, [cancelLoad, podRoot, repository, session]);

  const handleError = useCallback(
    async (error: unknown) => {
      if (isUnauthorized(error)) {
        await onAuthExpired?.();
      }
      if (mountedRef.current && errorCode(error) !== 'cancelled') {
        setErrorMessage(resolveErrorMessage(error));
      }
    },
    [onAuthExpired],
  );

  const loadContainer = useCallback(
    async (containerUrl: string, refreshing = false) => {
      if (!repository || !session) {
        return;
      }
      if (stackRef.current[stackRef.current.length - 1] !== containerUrl) {
        return;
      }

      cancelLoad();
      const controller = new AbortController();
      const generation = loadGenerationRef.current;
      loadAbortRef.current = controller;
      setErrorMessage(undefined);
      setIsRefreshing(refreshing);
      if (!refreshing) {
        setLoadState('loading');
      }

      try {
        const listed = await repository.listChildren(containerUrl, {
          signal: controller.signal,
        });
        if (
          !mountedRef.current ||
          controller.signal.aborted ||
          generation !== loadGenerationRef.current ||
          stackRef.current[stackRef.current.length - 1] !== containerUrl
        ) {
          return;
        }

        setEntries(listed);
        setLoadState('loaded');
        setIsRefreshing(false);
        setIsEnrichingMetadata(listed.length > 0);

        let cursor = 0;
        const enrichOne = async () => {
          while (cursor < listed.length && !controller.signal.aborted) {
            const index = cursor;
            cursor += 1;
            const entry = listed[index];
            try {
              const metadata = await repository.readMetadata(entryUrl(entry), {
                signal: controller.signal,
              });
              if (
                mountedRef.current &&
                !controller.signal.aborted &&
                generation === loadGenerationRef.current
              ) {
                setEntries(current =>
                  mergeMetadata(current, entryUrl(entry), metadata),
                );
              }
            } catch (error) {
              if (isUnauthorized(error)) {
                controller.abort();
                if (mountedRef.current) {
                  setIsEnrichingMetadata(false);
                }
                await handleError(error);
                return;
              }
              if (
                mountedRef.current &&
                !controller.signal.aborted &&
                generation === loadGenerationRef.current
              ) {
                setEntries(current =>
                  mergeMetadata(
                    current,
                    entryUrl(entry),
                    entry.metadata,
                    mapPodFileError(error),
                  ),
                );
              }
            }
          }
        };

        await Promise.all(
          Array.from({ length: Math.min(6, listed.length) }, () => enrichOne()),
        );
        if (
          mountedRef.current &&
          !controller.signal.aborted &&
          generation === loadGenerationRef.current
        ) {
          setIsEnrichingMetadata(false);
        }
      } catch (error) {
        if (!controller.signal.aborted && mountedRef.current) {
          setLoadState('error');
          setIsRefreshing(false);
          setIsEnrichingMetadata(false);
          await handleError(error);
        }
      } finally {
        if (loadAbortRef.current === controller) {
          loadAbortRef.current = null;
        }
      }
    },
    [cancelLoad, handleError, repository, session],
  );

  useEffect(() => {
    if (currentContainerUrl && repository && session) {
      loadContainer(currentContainerUrl).catch(() => undefined);
    }
  }, [currentContainerUrl, loadContainer, repository, session]);

  const refresh = useCallback(async () => {
    const activeContainerUrl = stackRef.current.at(-1);
    if (activeContainerUrl) {
      await loadContainer(activeContainerUrl, true);
    }
  }, [loadContainer]);

  const goToContainer = useCallback(
    (containerUrl: string) => {
      if (!containerUrl || stackRef.current.at(-1) === containerUrl) {
        return;
      }
      cancelLoad();
      const current = stackRef.current;
      const existingIndex = current.indexOf(containerUrl);
      const next =
        existingIndex >= 0
          ? current.slice(0, existingIndex + 1)
          : [...current, containerUrl];
      stackRef.current = next;
      setSelectedUrls(new Set());
      setSearchText('');
      setEntries([]);
      setIsRefreshing(false);
      setIsEnrichingMetadata(false);
      setLoadState('loading');
      setContainerStack(next);
    },
    [cancelLoad],
  );

  const enterContainer = useCallback(
    (entry: PodFileEntry) => {
      if (isContainer(entry)) {
        goToContainer(entryUrl(entry));
      }
    },
    [goToContainer],
  );

  const goBack = useCallback((): boolean => {
    if (stackRef.current.length <= 1) {
      return false;
    }
    cancelLoad();
    const next = stackRef.current.slice(0, -1);
    stackRef.current = next;
    setSelectedUrls(new Set());
    setSearchText('');
    setEntries([]);
    setIsRefreshing(false);
    setIsEnrichingMetadata(false);
    setLoadState('loading');
    setContainerStack(next);
    return true;
  }, [cancelLoad]);

  const entryForUrl = useCallback(
    (url: string) => entries.find(entry => entryUrl(entry) === url),
    [entries],
  );

  const visibleEntries = useMemo(() => {
    const query = searchText.trim().toLocaleLowerCase();
    const filtered = query
      ? entries.filter(entry =>
          entry.name.toLocaleLowerCase().includes(query),
        )
      : entries;
    return sortPodFileEntries(filtered, sort);
  }, [entries, searchText, sort]);

  const toggleSelection = useCallback((entry: PodFileEntry) => {
    setSelectedUrls(current => {
      const next = new Set(current);
      const url = entryUrl(entry);
      if (next.has(url)) {
        next.delete(url);
      } else {
        next.add(url);
      }
      return next;
    });
  }, []);

  const selectAllVisible = useCallback(() => {
    setSelectedUrls(new Set(visibleEntries.map(entryUrl)));
  }, [visibleEntries]);

  const clearSelection = useCallback(() => {
    setSelectedUrls(new Set());
  }, []);

  const clearMessage = useCallback(() => {
    setErrorMessage(undefined);
    setStatusMessage(undefined);
  }, []);

  const performOperation = useCallback(
    async <T,>(
      operation: FilesOperation,
      action: (signal: AbortSignal) => Promise<T>,
      successMessage?: string | ((result: T) => string),
    ): Promise<T> => {
      operationAbortRef.current?.abort();
      const controller = new AbortController();
      operationAbortRef.current = controller;
      setActiveOperation(operation);
      setErrorMessage(undefined);
      setStatusMessage(undefined);

      try {
        const result = await action(controller.signal);
        if (controller.signal.aborted) {
          throw new PodFileError('cancelled');
        }
        if (!controller.signal.aborted && mountedRef.current && successMessage) {
          setStatusMessage(
            typeof successMessage === 'function'
              ? successMessage(result)
              : successMessage,
          );
        }
        return result;
      } catch (error) {
        if (!controller.signal.aborted) {
          await handleError(error);
        }
        throw error;
      } finally {
        if (operationAbortRef.current === controller) {
          operationAbortRef.current = null;
          if (mountedRef.current) {
            setActiveOperation(null);
          }
        }
      }
    },
    [handleError],
  );

  const create = useCallback(
    async (
      kind: FilesCreateKind,
      name: string,
      contents?: string,
    ): Promise<PodFileEntry> => {
      if (!repository || !currentContainerUrl) {
        throw new Error(podFileErrorCopy.filesNotReady);
      }
      const defaults = filesCreateDefaults[kind];
      const created = await performOperation(
        'create',
        signal =>
          kind === 'folder'
            ? repository.createFolder({
                containerUrl: currentContainerUrl,
                name,
                signal,
              })
            : repository.createFile({
                containerUrl: currentContainerUrl,
                name,
                contents: contents ?? defaults.contents ?? '',
                mimeType: defaults.mimeType ?? 'text/plain',
                signal,
              }),
        kind === 'folder' ? filesCopy.createdFolder : filesCopy.createdFile,
      );
      await refresh();
      return created;
    },
    [currentContainerUrl, performOperation, refresh, repository],
  );

  const upload = useCallback(
    async (candidates: UploadCandidate[]): Promise<TransferProgress> => {
      if (!repository || !currentContainerUrl) {
        throw new Error(podFileErrorCopy.filesNotReady);
      }
      if (candidates.length === 0) {
        throw new Error(podFileErrorCopy.chooseAtLeastOneFile);
      }
      setUploadProgress({
        totalCount: candidates.length,
        completedCount: 0,
        succeededCount: 0,
        failures: [],
      } as TransferProgress);
      const result = await performOperation(
        'upload',
        signal =>
          repository.uploadFiles({
            containerUrl: currentContainerUrl,
            candidates,
            signal,
            onProgress: progress => {
              if (mountedRef.current && !signal.aborted) {
                setUploadProgress(progress);
              }
            },
          }),
        progress => {
          const value = progress as TransferProgress;
          return value.failures.length > 0
            ? [
                filesCopy.uploadPartial(
                  value.succeededCount,
                  value.totalCount,
                ),
                ...value.failures.map(failure =>
                  filesCopy.uploadFailure(
                    failure.candidate.name,
                    failure.error.message,
                  ),
                ),
              ].join('\n')
            : filesCopy.uploadComplete(value.succeededCount);
        },
      );
      setUploadProgress(result);
      await refresh();
      return result;
    },
    [currentContainerUrl, performOperation, refresh, repository],
  );

  const rename = useCallback(
    async (entry: PodFileEntry, name: string): Promise<PodFileEntry> => {
      if (!repository) {
        throw new Error(podFileErrorCopy.filesNotReady);
      }
      const result = await performOperation(
        'rename',
        signal => repository.rename({ entry, name, signal }),
        filesCopy.renamed,
      );
      setSelectedUrls(new Set());
      await refresh();
      return result;
    },
    [performOperation, refresh, repository],
  );

  const copy = useCallback(
    async (
      selectedEntries: PodFileEntry[],
      destinationContainerUrl: string,
    ) => {
      if (!repository) {
        throw new Error(podFileErrorCopy.filesNotReady);
      }
      await performOperation(
        'copy',
        async signal => {
          for (const entry of selectedEntries) {
            await repository.copy({
              entry,
              destinationContainerUrl,
              signal,
            });
          }
        },
        filesCopy.copied(selectedEntries.length),
      );
      setSelectedUrls(new Set());
      if (destinationContainerUrl === currentContainerUrl) {
        await refresh();
      }
    },
    [currentContainerUrl, performOperation, refresh, repository],
  );

  const move = useCallback(
    async (
      selectedEntries: PodFileEntry[],
      destinationContainerUrl: string,
    ) => {
      if (!repository) {
        throw new Error(podFileErrorCopy.filesNotReady);
      }
      await performOperation(
        'move',
        async signal => {
          for (const entry of selectedEntries) {
            await repository.move({
              entry,
              destinationContainerUrl,
              signal,
            });
          }
        },
        filesCopy.moved(selectedEntries.length),
      );
      setSelectedUrls(new Set());
      await refresh();
    },
    [performOperation, refresh, repository],
  );

  const deleteEntries = useCallback(
    async (selectedEntries: PodFileEntry[]) => {
      if (!repository) {
        throw new Error(podFileErrorCopy.filesNotReady);
      }
      await performOperation(
        'delete',
        async signal => {
          for (const entry of selectedEntries) {
            await repository.delete({ entry, signal });
          }
        },
        filesCopy.deleted(selectedEntries.length),
      );
      setSelectedUrls(new Set());
      await refresh();
    },
    [performOperation, refresh, repository],
  );

  const readText = useCallback(
    async (entry: PodFileEntry, signal?: AbortSignal) => {
      if (!repository) {
        throw new Error(podFileErrorCopy.filesNotReady);
      }
      try {
        return await repository.readText(entryUrl(entry), { signal });
      } catch (error) {
        if (!signal?.aborted) {
          await handleError(error);
        }
        throw error;
      }
    },
    [handleError, repository],
  );

  const saveText = useCallback(
    async (document: PodTextDocument, contents: string) => {
      if (!repository) {
        throw new Error(podFileErrorCopy.filesNotReady);
      }
      const saved = await performOperation(
        'save',
        signal => repository.saveText({ document, contents, signal }),
        filesCopy.saved,
      );
      await refresh();
      return saved;
    },
    [performOperation, refresh, repository],
  );

  const downloadToCache = useCallback(
    async (entry: PodFileEntry) => {
      if (!repository) {
        throw new Error(podFileErrorCopy.filesNotReady);
      }
      return performOperation('download', signal =>
        repository.downloadToCache(entryUrl(entry), { signal }),
      );
    },
    [performOperation, repository],
  );

  const listFolders = useCallback(
    async (containerUrl: string, signal?: AbortSignal) => {
      if (!repository) {
        throw new Error(podFileErrorCopy.filesNotReady);
      }
      try {
        const listed = await repository.listChildren(containerUrl, { signal });
        return listed
          .filter(isContainer)
          .sort((left, right) =>
            left.name.localeCompare(right.name, undefined, {
              numeric: true,
              sensitivity: 'base',
            }),
          );
      } catch (error) {
        if (!signal?.aborted) {
          await handleError(error);
        }
        throw error;
      }
    },
    [handleError, repository],
  );

  return {
    podRoot,
    currentContainerUrl,
    containerStack,
    entries,
    visibleEntries,
    loadState,
    isRefreshing,
    isEnrichingMetadata,
    searchText,
    sort,
    selectedUrls,
    isSelectionMode: selectedUrls.size > 0,
    activeOperation,
    uploadProgress,
    errorMessage,
    statusMessage,
    setSearchText,
    setSort,
    refresh,
    retry: refresh,
    enterContainer,
    goBack,
    goToContainer,
    entryForUrl,
    toggleSelection,
    selectAllVisible,
    clearSelection,
    clearMessage,
    reset,
    cancelOperation,
    create,
    upload,
    rename,
    copy,
    move,
    delete: deleteEntries,
    readText,
    saveText,
    downloadToCache,
    listFolders,
  };
}
