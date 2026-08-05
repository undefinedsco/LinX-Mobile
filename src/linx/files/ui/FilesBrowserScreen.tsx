import React, { useMemo, useState } from 'react';
import {
  Alert,
  Modal,
  Pressable,
  StyleSheet,
  Text,
  useColorScheme,
  useWindowDimensions,
  View,
} from 'react-native';
import {
  filesCopy,
  filesCreateDefaults,
  type FilesCreateKind,
} from '../copy';
import type { PodFileEntry, UploadCandidate } from '../domain/types';
import type { FilesExperienceState } from '../state/useFilesExperience';
import { LinxPalette, linxColors } from '../../ui/LinxPalette';
import {
  FilesList,
  FilesFilterBar,
  FilesMessageBanner,
  FilesSearchBar,
  FilesScopeBar,
  SelectionToolbar,
  UploadProgressBar,
  type FilesViewMode,
} from './FilesPrimitives';
import {
  AddWebSourceSheet,
  AddFilesSheet,
  ItemActionsSheet,
  NamePromptSheet,
  SortSheet,
} from './FilesSheets';
import type {FilesSourceIngestKind} from '../contract';
import type {SourceImportResult} from '../data/SourceImportService';
import type {SidecarService} from '../data/SidecarService';
import { DestinationPickerScreen, type DestinationMode } from './DestinationPickerScreen';
import {FilesSidecarInspectorSheet} from './FilesSidecarInspectorSheet';
import {FilesDirectoryTree, FilesTreeDrawer} from './FilesDirectoryTree';
import {
  displayNameForContainer,
  isContainerEntry,
  transferProgressValues,
} from './filePresentation';

export interface FilesBrowserScreenProps {
  experience: FilesExperienceState;
  onOpenFile(entry: PodFileEntry): void;
  onPickUploadFiles(): Promise<UploadCandidate[]>;
  onPickUploadDirectory?(): Promise<UploadCandidate[]>;
  onReleaseUploadAccess?(candidates: readonly UploadCandidate[]): Promise<void>;
  onOpenPendingChanges?(): void;
  onImportSource?(input: {
    sourceUri: string;
    title: string;
    sourceKind: FilesSourceIngestKind;
    containerUri: string;
  }): Promise<SourceImportResult>;
  sidecarService?: SidecarService;
  onAccessRequestStaged?(): void;
}

export interface FilesBrowserViewProps {
  experience: FilesExperienceState;
  isDark: boolean;
  currentFolderName: string;
  onBack(): void;
  onAdd(): void;
  onSort(): void;
  onOpen(entry: PodFileEntry): void;
  onMore(entry: PodFileEntry): void;
  onCopySelection(): void;
  onMoveSelection(): void;
  onDeleteSelection(): void;
  onOpenPendingChanges?(): void;
  onShowTree?(): void;
  displayEntries?: PodFileEntry[];
  mimeGroup?: string;
  tag?: string | null;
  tags?: string[];
  viewMode?: FilesViewMode;
  onMimeGroup?(value: string): void;
  onTag?(value: string | null): void;
  onViewMode?(value: FilesViewMode): void;
}

function ignorePromise(value: Promise<unknown> | void): void {
  Promise.resolve(value).catch(() => undefined);
}

export function FilesBrowserView({
  experience,
  isDark,
  currentFolderName,
  onBack,
  onAdd,
  onSort,
  onOpen,
  onMore,
  onCopySelection,
  onMoveSelection,
  onDeleteSelection,
  onOpenPendingChanges,
  onShowTree,
  displayEntries,
  mimeGroup = 'all',
  tag = null,
  tags = [],
  viewMode = 'list',
  onMimeGroup,
  onTag,
  onViewMode,
}: FilesBrowserViewProps) {
  const colors = linxColors(isDark);
  const canGoBack = experience.containerStack.length > 1;
  const progress = transferProgressValues(experience.uploadProgress);
  return (
    <View style={[styles.container, { backgroundColor: colors.background }]}>
      <View
        style={[
          styles.header,
          {
            backgroundColor: colors.backgroundAlt,
            borderBottomColor: colors.border,
          },
        ]}>
        <View style={styles.headerSide}>
          {canGoBack ? (
            <Pressable
              accessibilityLabel={filesCopy.backToParentFolder}
              accessibilityRole="button"
              onPress={onBack}
              style={styles.headerButton}>
              <Text style={[styles.headerAction, { color: LinxPalette.accent }]}>
                {filesCopy.back}
              </Text>
            </Pressable>
          ) : null}
          {onShowTree ? (
            <Pressable
              accessibilityLabel="Open file tree"
              accessibilityRole="button"
              onPress={onShowTree}
              style={styles.headerButton}>
              <Text style={[styles.headerAction, {color: LinxPalette.accent}]}>Tree</Text>
            </Pressable>
          ) : null}
        </View>
        <View style={styles.headerTitleWrap}>
          <Text
            numberOfLines={1}
            style={[styles.headerTitle, { color: colors.text }]}>
            {currentFolderName}
          </Text>
          <Text style={[styles.headerSubtitle, { color: colors.secondaryText }]}>
            {experience.isEnrichingMetadata
              ? filesCopy.syncingMetadata
              : filesCopy.title}
          </Text>
        </View>
        <View style={[styles.headerSide, styles.headerSideRight]}>
          {onOpenPendingChanges ? (
            <Pressable
              accessibilityLabel="Open pending changes"
              accessibilityRole="button"
              onPress={onOpenPendingChanges}
              style={styles.headerButton}>
              <Text style={[styles.headerAction, { color: LinxPalette.accent }]}>Pending</Text>
            </Pressable>
          ) : null}
          <Pressable
            accessibilityLabel={filesCopy.add}
            accessibilityRole="button"
            disabled={experience.activeOperation != null}
            onPress={onAdd}
            style={styles.headerButton}
            testID="files-add-button">
            <Text
              style={[
                styles.headerAction,
                { color: LinxPalette.accent },
                experience.activeOperation
                  ? styles.headerActionDisabled
                  : null,
              ]}>
              {filesCopy.add}
            </Text>
          </Pressable>
        </View>
      </View>

      {experience.errorMessage ? (
        <FilesMessageBanner
          isDark={isDark}
          kind="error"
          message={experience.errorMessage}
          onDismiss={experience.clearMessage}
        />
      ) : experience.statusMessage ? (
        <FilesMessageBanner
          isDark={isDark}
          kind="status"
          message={experience.statusMessage}
          onDismiss={experience.clearMessage}
        />
      ) : null}

      {!experience.isSelectionMode ? (
        <FilesScopeBar
          activeScope={experience.primaryScope}
          isDark={isDark}
          onChangeScope={experience.setPrimaryScope}
          onChangeViewMode={value => onViewMode?.(value)}
          viewMode={viewMode}
        />
      ) : null}

      {!experience.isSelectionMode ? (
        <>
          <FilesSearchBar
            isDark={isDark}
            onChangeText={experience.setSearchText}
            onSort={onSort}
            value={experience.searchText}
          />
          <FilesFilterBar
            activeMimeGroup={mimeGroup}
            activeTag={tag}
            isDark={isDark}
            onMimeGroup={value => onMimeGroup?.(value)}
            onTag={value => onTag?.(value)}
            tags={tags}
          />
        </>
      ) : null}

      <FilesList
        entries={displayEntries ?? experience.visibleEntries}
        favoriteUrls={experience.favoriteUrls}
        isDark={isDark}
        loadState={experience.loadState}
        onAdd={onAdd}
        onMore={onMore}
        onToggleFavorite={entry => ignorePromise(experience.toggleFavorite(entry))}
        onOpen={onOpen}
        onRefresh={() => ignorePromise(experience.refresh())}
        onRetry={() => ignorePromise(experience.retry())}
        onToggle={experience.toggleSelection}
        refreshing={experience.isRefreshing}
        searchActive={experience.searchText.trim().length > 0}
        selectedUrls={experience.selectedUrls}
        selectionMode={experience.isSelectionMode}
        viewMode={viewMode}
      />

      {experience.isSelectionMode ? (
        <SelectionToolbar
          busy={experience.activeOperation != null}
          count={experience.selectedUrls.size}
          isDark={isDark}
          onCancel={experience.clearSelection}
          onCopy={onCopySelection}
          onDelete={onDeleteSelection}
          onMove={onMoveSelection}
          onSelectAll={experience.selectAllVisible}
        />
      ) : null}

      {experience.activeOperation === 'upload' &&
      experience.uploadProgress &&
      progress &&
      progress.completed < progress.total ? (
        <UploadProgressBar
          isDark={isDark}
          onCancel={experience.cancelOperation}
          progress={experience.uploadProgress}
        />
      ) : null}
    </View>
  );
}

interface DestinationRequest {
  mode: DestinationMode;
  sources: PodFileEntry[];
}

interface NameRequest {
  kind: 'create' | 'rename';
  createKind?: FilesCreateKind;
  entry?: PodFileEntry;
}

export function FilesBrowserScreen({
  experience,
  onOpenFile,
  onPickUploadFiles,
  onPickUploadDirectory,
  onReleaseUploadAccess,
  onOpenPendingChanges,
  onImportSource,
  sidecarService,
  onAccessRequestStaged,
}: FilesBrowserScreenProps) {
  const isDark = useColorScheme() === 'dark';
  const {width} = useWindowDimensions();
  const isTablet = width >= 768;
  const [showAdd, setShowAdd] = useState(false);
  const [showSort, setShowSort] = useState(false);
  const [actionEntry, setActionEntry] = useState<PodFileEntry>();
  const [destination, setDestination] = useState<DestinationRequest>();
  const [nameRequest, setNameRequest] = useState<NameRequest>();
  const [nameDraft, setNameDraft] = useState('');
  const [viewMode, setViewMode] = useState<FilesViewMode>('list');
  const [mimeGroup, setMimeGroup] = useState('all');
  const [tag, setTag] = useState<string | null>(null);
  const [showAddWeb, setShowAddWeb] = useState(false);
  const [sourceUri, setSourceUri] = useState('');
  const [sourceTitle, setSourceTitle] = useState('');
  const [sourceKind, setSourceKind] = useState<FilesSourceIngestKind>('url');
  const [sourceBusy, setSourceBusy] = useState(false);
  const [sourceError, setSourceError] = useState<string>();
  const [sidecarEntry, setSidecarEntry] = useState<PodFileEntry>();
  const [showTree, setShowTree] = useState(false);

  const currentFolderName = displayNameForContainer(
    experience.currentContainerUrl ?? experience.podRoot ?? '',
    experience.podRoot,
  );

  const selectedEntries = useMemo(
    () =>
      experience.entries.filter(entry =>
        experience.selectedUrls.has(entry.url),
      ),
    [experience.entries, experience.selectedUrls],
  );

  const tags = useMemo(
    () => Array.from(new Set(experience.entries.flatMap(entry => entry.tags ?? []))).sort(),
    [experience.entries],
  );
  const displayEntries = useMemo(
    () => experience.visibleEntries.filter(entry => {
      const mimeType = entry.metadata?.mimeType?.toLowerCase() ?? '';
      const matchesTag = !tag || entry.tags?.includes(tag);
      const matchesMime =
        mimeGroup === 'all' ||
        (mimeGroup === 'structured' && entry.semanticKind === 'structured-data') ||
        (mimeGroup === 'text' && (mimeType.startsWith('text/') || mimeType.includes('json'))) ||
        (mimeGroup === 'media' && (mimeType.startsWith('image/') || mimeType.startsWith('audio/') || mimeType.startsWith('video/') || mimeType === 'application/pdf'));
      return Boolean(matchesTag && matchesMime);
    }),
    [experience.visibleEntries, mimeGroup, tag],
  );

  const open = (entry: PodFileEntry) => {
    if (isContainerEntry(entry)) {
      experience.enterContainer(entry);
    } else {
      onOpenFile(entry);
    }
  };

  const startCreate = (kind: FilesCreateKind) => {
    setShowAdd(false);
    setNameRequest({ kind: 'create', createKind: kind });
    setNameDraft(filesCreateDefaults[kind].name);
  };

  const startRename = (entry: PodFileEntry) => {
    setActionEntry(undefined);
    setNameRequest({ kind: 'rename', entry });
    setNameDraft(entry.name);
  };

  const submitName = async () => {
    const request = nameRequest;
    if (!request) {
      return;
    }
    const name = nameDraft.trim();
    if (!name) {
      return;
    }
    if (request.kind === 'rename' && request.entry) {
      await experience.rename(request.entry, name);
    } else if (request.createKind) {
      await experience.create(request.createKind, name);
    }
    setNameRequest(undefined);
  };

  const requestDelete = (entries: PodFileEntry[]) => {
    setActionEntry(undefined);
    if (entries.length === 0) {
      return;
    }
    Alert.alert(
      filesCopy.deleteTitle,
      entries.length === 1
        ? filesCopy.deleteOne(entries[0].name)
        : filesCopy.deleteMany(entries.length),
      [
        { text: filesCopy.cancel, style: 'cancel' },
        {
          text: filesCopy.delete,
          style: 'destructive',
          onPress: () => ignorePromise(experience.delete(entries)),
        },
      ],
    );
  };

  const startDestination = (
    mode: DestinationMode,
    sources: PodFileEntry[],
  ) => {
    setActionEntry(undefined);
    if (sources.length > 0) {
      setDestination({ mode, sources });
    }
  };

  const chooseDestination = async (containerUrl: string) => {
    const request = destination;
    if (!request) {
      return;
    }
    if (request.mode === 'copy') {
      await experience.copy(request.sources, containerUrl);
    } else {
      await experience.move(request.sources, containerUrl);
    }
    setDestination(undefined);
  };

  const upload = async () => {
    setShowAdd(false);
    const candidates = await onPickUploadFiles();
    if (candidates.length > 0) {
      await experience.upload(candidates);
    }
  };

  const uploadDirectory = async () => {
    if (!onPickUploadDirectory) return;
    setShowAdd(false);
    const candidates = await onPickUploadDirectory();
    try {
      if (candidates.length > 0) await experience.upload(candidates);
    } finally {
      await onReleaseUploadAccess?.(candidates);
    }
  };

  const importSource = async () => {
    const containerUri = experience.currentContainerUrl;
    if (!onImportSource || !containerUri || sourceBusy) return;
    setSourceBusy(true);
    setSourceError(undefined);
    try {
      await onImportSource({
        sourceUri: sourceUri.trim(),
        title: sourceTitle.trim(),
        sourceKind,
        containerUri,
      });
      setShowAddWeb(false);
      setSourceUri('');
      setSourceTitle('');
      setSourceKind('url');
    } catch (error) {
      setSourceError(error instanceof Error ? error.message : String(error));
    } finally {
      setSourceBusy(false);
    }
  };

  return (
    <>
      <View style={styles.explorerShell}>
        {isTablet ? (
          <View style={[styles.tabletSidebar, {borderRightColor: linxColors(isDark).border}]}>
            <FilesDirectoryTree experience={experience} />
          </View>
        ) : null}
        <View style={styles.explorerWorkspace}>
          <FilesBrowserView
            currentFolderName={currentFolderName}
            experience={experience}
            isDark={isDark}
            onAdd={() => setShowAdd(true)}
            onBack={() => {
              experience.goBack();
            }}
            onCopySelection={() => startDestination('copy', selectedEntries)}
            onDeleteSelection={() => requestDelete(selectedEntries)}
            displayEntries={displayEntries}
            mimeGroup={mimeGroup}
            onMimeGroup={setMimeGroup}
            onMore={setActionEntry}
            onMoveSelection={() => startDestination('move', selectedEntries)}
            onOpen={open}
            onOpenPendingChanges={onOpenPendingChanges}
            onShowTree={isTablet ? undefined : () => setShowTree(true)}
            onSort={() => setShowSort(true)}
            onTag={setTag}
            onViewMode={setViewMode}
            tag={tag}
            tags={tags}
            viewMode={viewMode}
          />
        </View>
      </View>
      {!isTablet ? (
        <FilesTreeDrawer
          experience={experience}
          onClose={() => setShowTree(false)}
          visible={showTree}
        />
      ) : null}

      <AddFilesSheet
        onChoose={startCreate}
        onClose={() => setShowAdd(false)}
        onUpload={() => ignorePromise(upload())}
        onUploadFolder={onPickUploadDirectory ? () => ignorePromise(uploadDirectory()) : undefined}
        onAddWeb={onImportSource ? () => {
          setShowAdd(false);
          setShowAddWeb(true);
        } : undefined}
        visible={showAdd}
      />
      <AddWebSourceSheet
        busy={sourceBusy}
        error={sourceError}
        onChangeSourceKind={setSourceKind}
        onChangeSourceUri={setSourceUri}
        onChangeTitle={setSourceTitle}
        onClose={() => {
          setShowAddWeb(false);
          setSourceError(undefined);
        }}
        onSubmit={() => ignorePromise(importSource())}
        sourceKind={sourceKind}
        sourceUri={sourceUri}
        title={sourceTitle}
        visible={showAddWeb}
      />
      <SortSheet
        onChange={next => {
          experience.setSort(next);
          setShowSort(false);
        }}
        onClose={() => setShowSort(false)}
        sort={experience.sort}
        visible={showSort}
      />
      <ItemActionsSheet
        itemName={actionEntry?.name ?? ''}
        onClose={() => setActionEntry(undefined)}
        onCopy={() =>
          actionEntry && startDestination('copy', [actionEntry])
        }
        onDelete={() => actionEntry && requestDelete([actionEntry])}
        onMove={() =>
          actionEntry && startDestination('move', [actionEntry])
        }
        onInspect={sidecarService ? () => {
          if (actionEntry) setSidecarEntry(actionEntry);
          setActionEntry(undefined);
        } : undefined}
        onRename={() => actionEntry && startRename(actionEntry)}
        visible={actionEntry != null}
      />
      {sidecarService ? (
        <FilesSidecarInspectorSheet
          entry={sidecarEntry}
          onClose={() => setSidecarEntry(undefined)}
          onStaged={() => {
            experience.setStatusMessage?.('Access request added to Pending Changes.');
            onAccessRequestStaged?.();
          }}
          service={sidecarService}
          visible={sidecarEntry != null}
        />
      ) : null}
      <NamePromptSheet
        actionLabel={
          nameRequest?.kind === 'rename' ? filesCopy.rename : filesCopy.create
        }
        busy={experience.activeOperation != null}
        label={
          nameRequest?.createKind === 'folder'
            ? filesCopy.folderName
            : filesCopy.fileName
        }
        onChangeText={setNameDraft}
        onClose={() => setNameRequest(undefined)}
        onSubmit={() => ignorePromise(submitName())}
        title={
          nameRequest?.kind === 'rename'
            ? filesCopy.rename
            : nameRequest?.createKind === 'folder'
              ? filesCopy.newFolder
              : filesCopy.newFile
        }
        value={nameDraft}
        visible={nameRequest != null}
      />

      <Modal
        animationType="slide"
        onRequestClose={() => setDestination(undefined)}
        presentationStyle="pageSheet"
        visible={destination != null}>
        {destination ? (
          <DestinationPickerScreen
            experience={experience}
            mode={destination.mode}
            onCancel={() => setDestination(undefined)}
            onChoose={chooseDestination}
            sources={destination.sources}
          />
        ) : null}
      </Modal>
    </>
  );
}

const styles = StyleSheet.create({
  explorerShell: {
    flex: 1,
    flexDirection: 'row',
  },
  explorerWorkspace: {
    flex: 1,
  },
  tabletSidebar: {
    borderRightWidth: StyleSheet.hairlineWidth,
    maxWidth: 330,
    minWidth: 250,
    width: '30%',
  },
  container: {
    flex: 1,
  },
  header: {
    alignItems: 'center',
    borderBottomWidth: StyleSheet.hairlineWidth,
    flexDirection: 'row',
    minHeight: 58,
    paddingHorizontal: 8,
  },
  headerSide: {
    alignItems: 'flex-start',
    flexDirection: 'row',
    width: 118,
  },
  headerSideRight: {
    alignItems: 'flex-end',
  },
  headerButton: {
    alignItems: 'center',
    justifyContent: 'center',
    minHeight: 44,
    minWidth: 54,
    paddingHorizontal: 6,
  },
  headerAction: {
    fontSize: 14,
    fontWeight: '600',
  },
  headerActionDisabled: {
    opacity: 0.4,
  },
  headerTitleWrap: {
    alignItems: 'center',
    flex: 1,
  },
  headerTitle: {
    fontSize: 17,
    fontWeight: '600',
    maxWidth: 210,
  },
  headerSubtitle: {
    fontSize: 11,
    marginTop: 2,
  },
});
