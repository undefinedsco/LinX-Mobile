import React from 'react';
import ReactTestRenderer from 'react-test-renderer';
import { Alert, BackHandler, Platform } from 'react-native';
import type {
  PodFileEntry,
  PodTextDocument,
} from '../src/linx/files/domain';
import type { FilesExperienceState } from '../src/linx/files/state';
import {
  DestinationPickerScreen,
  FileDetailView,
  FilesBrowserScreen,
  FilesBrowserView,
  TextEditorScreen,
  TextEditorView,
} from '../src/linx/files/ui';

beforeEach(() => {
  jest.useFakeTimers();
});

afterEach(() => {
  ReactTestRenderer.act(() => {
    jest.runOnlyPendingTimers();
  });
  jest.useRealTimers();
  jest.restoreAllMocks();
});

const ROOT = 'https://pod.example/alice/';
const FOLDER: PodFileEntry = {
  id: `${ROOT}docs/`,
  url: `${ROOT}docs/`,
  name: 'docs',
  kind: 'container',
};
const FILE: PodFileEntry = {
  id: `${ROOT}notes.md`,
  url: `${ROOT}notes.md`,
  name: 'notes.md',
  kind: 'resource',
  metadata: {
    mimeType: 'text/markdown',
    byteCount: 1200,
    modifiedAt: new Date('2026-02-03T04:05:06.000Z'),
    etag: '"one"',
  },
};
const DOCUMENT: PodTextDocument = {
  url: FILE.url,
  content: '# Notes',
  mimeType: 'text/markdown',
  etag: '"one"',
  byteCount: 7,
  readOnly: false,
};

function makeExperience(
  overrides: Partial<FilesExperienceState> = {},
): FilesExperienceState {
  const entries = overrides.entries ?? [FOLDER, FILE];
  const {
    primaryScope = 'all',
    locationScope = { kind: 'all' },
    entryScope = { kind: 'all' },
    setPrimaryScope = jest.fn(),
    favorites = [],
    favoriteUrls = new Set<string>(),
    toggleFavorite = jest.fn().mockResolvedValue(undefined),
    restoredSceneTarget = null,
    workspaceContainerUri = null,
    setSceneResourceUrl = jest.fn(),
    consumeRestoredSceneTarget = jest.fn(),
    ...rest
  } = overrides;
  return {
    podRoot: ROOT,
    currentContainerUrl: ROOT,
    containerStack: [ROOT],
    entries,
    visibleEntries: entries,
    loadState: 'loaded',
    isRefreshing: false,
    isEnrichingMetadata: false,
    searchText: '',
    sort: { field: 'name', direction: 'ascending' },
    selectedUrls: new Set(),
    isSelectionMode: false,
    activeOperation: null,
    uploadProgress: null,
    primaryScope,
    locationScope,
    entryScope,
    setPrimaryScope,
    favorites,
    favoriteUrls,
    toggleFavorite,
    restoredSceneTarget,
    workspaceContainerUri,
    setSceneResourceUrl,
    consumeRestoredSceneTarget,
    setSearchText: jest.fn(),
    setSort: jest.fn(),
    refresh: jest.fn().mockResolvedValue(undefined),
    retry: jest.fn().mockResolvedValue(undefined),
    enterContainer: jest.fn(),
    goBack: jest.fn().mockReturnValue(false),
    goToContainer: jest.fn(),
    entryForUrl: jest.fn((url: string) =>
      entries.find(entry => entry.url === url),
    ),
    toggleSelection: jest.fn(),
    selectAllVisible: jest.fn(),
    clearSelection: jest.fn(),
    clearMessage: jest.fn(),
    reset: jest.fn(),
    cancelOperation: jest.fn(),
    create: jest.fn().mockResolvedValue(FILE),
    upload: jest.fn().mockResolvedValue({
      totalCount: 0,
      completedCount: 0,
      succeededCount: 0,
      failures: [],
    }),
    rename: jest.fn().mockResolvedValue(FILE),
    copy: jest.fn().mockResolvedValue(undefined),
    move: jest.fn().mockResolvedValue(undefined),
    delete: jest.fn().mockResolvedValue(undefined),
    readText: jest.fn().mockResolvedValue(DOCUMENT),
    saveText: jest.fn().mockResolvedValue(DOCUMENT),
    downloadToCache: jest.fn().mockResolvedValue('file:///cache/notes.md'),
    listFolders: jest.fn().mockResolvedValue([]),
    ...rest,
  };
}

function pressableFor(
  node: ReactTestRenderer.ReactTestInstance,
): ReactTestRenderer.ReactTestInstance {
  let current: ReactTestRenderer.ReactTestInstance | null = node;
  while (current && typeof current.props.onPress !== 'function') {
    current = current.parent;
  }
  if (!current) {
    throw new Error('Expected an ancestor Pressable.');
  }
  return current;
}

function deferred<T>() {
  let resolve!: (value: T) => void;
  const promise = new Promise<T>(resolvePromise => {
    resolve = resolvePromise;
  });
  return { promise, resolve };
}

test('browser view exposes search, folder opening, and long-press selection', async () => {
  const experience = makeExperience();
  const onOpen = jest.fn();
  let renderer!: ReactTestRenderer.ReactTestRenderer;

  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(
      <FilesBrowserView
        currentFolderName="Pod"
        experience={experience}
        isDark={false}
        onAdd={jest.fn()}
        onBack={jest.fn()}
        onCopySelection={jest.fn()}
        onDeleteSelection={jest.fn()}
        onMore={jest.fn()}
        onMoveSelection={jest.fn()}
        onOpen={onOpen}
        onSort={jest.fn()}
      />,
    );
  });

  const folderRow = renderer.root.findByProps({
    accessibilityLabel: 'Open folder docs',
  });
  await ReactTestRenderer.act(async () => folderRow.props.onPress());
  expect(onOpen).toHaveBeenCalledWith(FOLDER);

  await ReactTestRenderer.act(async () => folderRow.props.onLongPress());
  expect(experience.toggleSelection).toHaveBeenCalledWith(FOLDER);
  await ReactTestRenderer.act(async () => folderRow.props.onPress());
  expect(onOpen).toHaveBeenCalledTimes(1);

  const search = renderer.root.findByProps({
    testID: 'files-search-input',
  });
  await ReactTestRenderer.act(async () => search.props.onChangeText('note'));
  expect(experience.setSearchText).toHaveBeenCalledWith('note');
  expect(
    renderer.root.findByProps({
      accessibilityLabel: 'More actions for notes.md',
    }),
  ).toBeTruthy();

  await ReactTestRenderer.act(async () => renderer.unmount());
});

test('browser screen creates a markdown file from the Add sheet', async () => {
  const create = jest.fn().mockResolvedValue(FILE);
  const experience = makeExperience({ create });
  let renderer!: ReactTestRenderer.ReactTestRenderer;

  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(
      <FilesBrowserScreen
        experience={experience}
        onOpenFile={jest.fn()}
        onPickUploadFiles={jest.fn().mockResolvedValue([])}
      />,
    );
  });

  await ReactTestRenderer.act(async () => {
    renderer.root.findByProps({ testID: 'files-add-button' }).props.onPress();
  });
  const newMarkdownLabel = renderer.root.findByProps({
    children: 'New Markdown File',
  });
  await ReactTestRenderer.act(async () => {
    pressableFor(newMarkdownLabel).props.onPress();
  });
  expect(
    renderer.root.findByProps({ testID: 'files-name-input' }).props.value,
  ).toBe('Untitled.md');

  await ReactTestRenderer.act(async () => {
    renderer.root.findByProps({ testID: 'files-name-submit' }).props.onPress();
    await Promise.resolve();
  });
  expect(create).toHaveBeenCalledWith('markdown', 'Untitled.md');

  await ReactTestRenderer.act(async () => renderer.unmount());
});

test('browser renders native byte progress for a large in-flight upload', async () => {
  const experience = makeExperience({
    activeOperation: 'upload',
    uploadProgress: {
      totalCount: 1,
      completedCount: 0,
      succeededCount: 0,
      failures: [],
      transferredBytes: 4_200_000,
      totalBytes: 8_400_000,
    },
  });
  let renderer!: ReactTestRenderer.ReactTestRenderer;

  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(
      <FilesBrowserView
        currentFolderName="Pod"
        experience={experience}
        isDark={false}
        onAdd={jest.fn()}
        onBack={jest.fn()}
        onCopySelection={jest.fn()}
        onDeleteSelection={jest.fn()}
        onMore={jest.fn()}
        onMoveSelection={jest.fn()}
        onOpen={jest.fn()}
        onSort={jest.fn()}
      />,
    );
  });

  expect(
    renderer.root.findByProps({
      children: 'Uploading 0 of 1 · 4.2 MB of 8.4 MB',
    }),
  ).toBeTruthy();

  await ReactTestRenderer.act(async () => renderer.unmount());
});

test('text editor renders conflict recovery and accessible save state', async () => {
  const onReload = jest.fn();
  const onSave = jest.fn();
  let renderer!: ReactTestRenderer.ReactTestRenderer;

  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(
      <TextEditorView
        conflict
        dirty
        draft="# Changed"
        entry={FILE}
        errorMessage="Conflict"
        isDark={false}
        loading={false}
        onChangeText={jest.fn()}
        onClose={jest.fn()}
        onReload={onReload}
        onSave={onSave}
        readOnly={false}
        saving={false}
      />,
    );
  });

  expect(
    renderer.root.findByProps({
      children:
        'This file changed on the server. Reload it before saving again.',
    }),
  ).toBeTruthy();
  await ReactTestRenderer.act(async () => {
    renderer.root.findByProps({ testID: 'text-editor-save' }).props.onPress();
  });
  expect(onSave).toHaveBeenCalledTimes(1);
  const reloadText = renderer.root.findByProps({ children: 'Reload' });
  await ReactTestRenderer.act(async () =>
    pressableFor(reloadText).props.onPress(),
  );
  expect(onReload).toHaveBeenCalledTimes(1);

  await ReactTestRenderer.act(async () => renderer.unmount());
});

test('text editor blocks close, Android back, and pending discard while saving', async () => {
  const originalPlatformOS = Platform.OS;
  Object.defineProperty(Platform, 'OS', {
    configurable: true,
    value: 'android',
  });
  let handleBack: (() => boolean | null | undefined) | undefined;
  jest
    .spyOn(BackHandler, 'addEventListener')
    .mockImplementation((_eventName, handler) => {
      handleBack = handler;
      return { remove: jest.fn() };
    });
  const alert = jest.spyOn(Alert, 'alert').mockImplementation(() => {});
  const saveResult = deferred<PodTextDocument>();
  const saveText = jest.fn().mockReturnValue(saveResult.promise);
  const onClose = jest.fn();
  const experience = makeExperience({ saveText });
  let renderer!: ReactTestRenderer.ReactTestRenderer;

  try {
    await ReactTestRenderer.act(async () => {
      renderer = ReactTestRenderer.create(
        <TextEditorScreen
          entry={FILE}
          experience={experience}
          onClose={onClose}
        />,
      );
      await Promise.resolve();
      await Promise.resolve();
    });
    await ReactTestRenderer.act(async () => {
      renderer.root
        .findByProps({ testID: 'text-editor-input' })
        .props.onChangeText('# Saving');
    });

    await ReactTestRenderer.act(async () => {
      renderer.root
        .findByProps({ testID: 'text-editor-close' })
        .props.onPress();
    });
    expect(alert).toHaveBeenCalledTimes(1);
    const discard = alert.mock.calls[0][2]?.find(
      button => button.text === 'Discard',
    );
    expect(discard).toBeDefined();

    await ReactTestRenderer.act(async () => {
      renderer.root
        .findByProps({ testID: 'text-editor-save' })
        .props.onPress();
      await Promise.resolve();
    });
    const closeButton = renderer.root.findByProps({
      testID: 'text-editor-close',
    });
    expect(closeButton.props.disabled).toBe(true);

    await ReactTestRenderer.act(async () => {
      closeButton.props.onPress();
      expect(handleBack?.()).toBe(true);
      discard?.onPress?.();
    });
    expect(alert).toHaveBeenCalledTimes(1);
    expect(onClose).not.toHaveBeenCalled();

    await ReactTestRenderer.act(async () => {
      saveResult.resolve({
        ...DOCUMENT,
        content: '# Saving',
        etag: '"two"',
      });
      await Promise.resolve();
      await Promise.resolve();
    });
    await ReactTestRenderer.act(async () => {
      renderer.root
        .findByProps({ testID: 'text-editor-close' })
        .props.onPress();
    });
    expect(onClose).toHaveBeenCalledTimes(1);
  } finally {
    Object.defineProperty(Platform, 'OS', {
      configurable: true,
      value: originalPlatformOS,
    });
    if (renderer) {
      await ReactTestRenderer.act(async () => renderer.unmount());
    }
  }
});

test('file detail exposes raw text, metadata, preview, and export callbacks', async () => {
  const onEdit = jest.fn();
  const onExport = jest.fn();
  let renderer!: ReactTestRenderer.ReactTestRenderer;

  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(
      <FileDetailView
        canEdit
        document={DOCUMENT}
        entry={FILE}
        isDark={false}
        loading={false}
        onBack={jest.fn()}
        onEdit={onEdit}
        onExport={onExport}
        onPreview={jest.fn()}
        onRetry={jest.fn()}
        transferring={null}
      />,
    );
  });

  expect(renderer.root.findByProps({ children: '# Notes' })).toBeTruthy();
  expect(renderer.root.findByProps({ children: '1.2 KB' })).toBeTruthy();
  const editText = renderer.root.findByProps({ children: 'Edit' });
  await ReactTestRenderer.act(async () =>
    pressableFor(editText).props.onPress(),
  );
  expect(onEdit).toHaveBeenCalledTimes(1);
  const exportText = renderer.root.findByProps({ children: 'Export' });
  await ReactTestRenderer.act(async () =>
    pressableFor(exportText).props.onPress(),
  );
  expect(onExport).toHaveBeenCalledTimes(1);

  await ReactTestRenderer.act(async () => renderer.unmount());
});

test('destination picker lists folders and rejects a selected folder as destination', async () => {
  const experience = makeExperience({
    listFolders: jest.fn().mockResolvedValue([FOLDER]),
  });
  const onChoose = jest.fn();
  let renderer!: ReactTestRenderer.ReactTestRenderer;

  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(
      <DestinationPickerScreen
        experience={experience}
        mode="move"
        onCancel={jest.fn()}
        onChoose={onChoose}
        sources={[FOLDER]}
      />,
    );
    await Promise.resolve();
  });

  await ReactTestRenderer.act(async () => {
    renderer.root
      .findByProps({ accessibilityLabel: 'Open folder docs' })
      .props.onPress();
    await Promise.resolve();
  });

  const choose = renderer.root.findByProps({
    testID: 'destination-choose-button',
  });
  expect(choose.props.disabled).toBe(true);
  expect(onChoose).not.toHaveBeenCalled();

  await ReactTestRenderer.act(async () => renderer.unmount());
});
