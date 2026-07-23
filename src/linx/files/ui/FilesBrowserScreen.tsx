import React, { useMemo, useState } from 'react';
import {
  Alert,
  Modal,
  Pressable,
  StyleSheet,
  Text,
  useColorScheme,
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
  FilesMessageBanner,
  FilesSearchBar,
  SelectionToolbar,
  UploadProgressBar,
} from './FilesPrimitives';
import {
  AddFilesSheet,
  ItemActionsSheet,
  NamePromptSheet,
  SortSheet,
} from './FilesSheets';
import { DestinationPickerScreen, type DestinationMode } from './DestinationPickerScreen';
import {
  displayNameForContainer,
  isContainerEntry,
  transferProgressValues,
} from './filePresentation';

export interface FilesBrowserScreenProps {
  experience: FilesExperienceState;
  onOpenFile(entry: PodFileEntry): void;
  onPickUploadFiles(): Promise<UploadCandidate[]>;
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
        <FilesSearchBar
          isDark={isDark}
          onChangeText={experience.setSearchText}
          onSort={onSort}
          value={experience.searchText}
        />
      ) : null}

      <FilesList
        entries={experience.visibleEntries}
        isDark={isDark}
        loadState={experience.loadState}
        onAdd={onAdd}
        onMore={onMore}
        onOpen={onOpen}
        onRefresh={() => ignorePromise(experience.refresh())}
        onRetry={() => ignorePromise(experience.retry())}
        onToggle={experience.toggleSelection}
        refreshing={experience.isRefreshing}
        searchActive={experience.searchText.trim().length > 0}
        selectedUrls={experience.selectedUrls}
        selectionMode={experience.isSelectionMode}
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
}: FilesBrowserScreenProps) {
  const isDark = useColorScheme() === 'dark';
  const [showAdd, setShowAdd] = useState(false);
  const [showSort, setShowSort] = useState(false);
  const [actionEntry, setActionEntry] = useState<PodFileEntry>();
  const [destination, setDestination] = useState<DestinationRequest>();
  const [nameRequest, setNameRequest] = useState<NameRequest>();
  const [nameDraft, setNameDraft] = useState('');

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

  return (
    <>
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
        onMore={setActionEntry}
        onMoveSelection={() => startDestination('move', selectedEntries)}
        onOpen={open}
        onSort={() => setShowSort(true)}
      />

      <AddFilesSheet
        onChoose={startCreate}
        onClose={() => setShowAdd(false)}
        onUpload={() => ignorePromise(upload())}
        visible={showAdd}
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
        onRename={() => actionEntry && startRename(actionEntry)}
        visible={actionEntry != null}
      />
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
    width: 72,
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
