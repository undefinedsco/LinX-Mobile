import React from 'react';
import ReactTestRenderer from 'react-test-renderer';
import App from '../App';
import { useLinxApp } from '../src/linx/app';
import type { LinxAppState } from '../src/linx/app';
import type { LinxChatAppState } from '../src/linx/chat/useLinxChatApp';
import type { PodFileEntry } from '../src/linx/files/domain';
import {
  exportCachedFile,
  previewCachedFile,
} from '../src/linx/files/platform/documentActions';
import type { FilesExperienceState } from '../src/linx/files/state';

jest.mock('react-native-markdown-display', () => {
  const ReactMock = require('react');
  const { Text: MockText } = require('react-native');
  return ({ children }: { children: React.ReactNode }) =>
    ReactMock.createElement(MockText, null, children);
});

jest.mock('react-native-safe-area-context', () => {
  const ReactMock = require('react');
  const { View: MockView } = require('react-native');
  const insets = { top: 0, right: 0, bottom: 0, left: 0 };
  const frame = { x: 0, y: 0, width: 390, height: 844 };
  return {
    SafeAreaInsetsContext: ReactMock.createContext(insets),
    SafeAreaFrameContext: ReactMock.createContext(frame),
    SafeAreaProvider: ({ children }: { children: React.ReactNode }) =>
      ReactMock.createElement(MockView, null, children),
    SafeAreaView: ({ children, style }: { children: React.ReactNode; style?: unknown }) =>
      ReactMock.createElement(MockView, { style }, children),
    initialWindowMetrics: { insets, frame },
    useSafeAreaFrame: () => frame,
    useSafeAreaInsets: () => insets,
  };
});

jest.mock('../src/linx/app', () => ({
  useLinxApp: jest.fn(),
}));

jest.mock('../src/linx/files/platform/documentActions', () => ({
  DocumentActionCancelledError: class extends Error {},
  exportCachedFile: jest.fn().mockResolvedValue(undefined),
  pickUploadCandidates: jest.fn().mockResolvedValue([]),
  previewCachedFile: jest.fn().mockResolvedValue(undefined),
}));

const mockedUseLinxApp = useLinxApp as jest.MockedFunction<
  typeof useLinxApp
>;

function makeAppState(
  overrides: Partial<LinxChatAppState> = {},
): LinxChatAppState {
  const { storageCandidates = [], ...rest } = overrides;
  return {
    phase: 'unauthenticated',
    session: null,
    activeModelId: 'linx-lite',
    threads: [],
    selectedThread: null,
    messages: [],
    isSending: false,
    isLoadingMessages: false,
    isUsingCachedFallback: false,
    canLoadMoreMessages: false,
    storageCandidates,
    login: jest.fn().mockResolvedValue(undefined),
    selectStorage: jest.fn().mockResolvedValue(undefined),
    logout: jest.fn().mockResolvedValue(undefined),
    retry: jest.fn().mockResolvedValue(undefined),
    newChat: jest.fn().mockResolvedValue(undefined),
    selectThread: jest.fn().mockResolvedValue(undefined),
    sendMessage: jest.fn().mockResolvedValue(undefined),
    loadMoreMessages: jest.fn().mockResolvedValue(undefined),
    cancelSend: jest.fn(),
    clearError: jest.fn(),
    ...rest,
  };
}

function makeFilesState(
  overrides: Partial<FilesExperienceState> = {},
): FilesExperienceState {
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
    podRoot: 'https://alice.example/',
    currentContainerUrl: 'https://alice.example/',
    containerStack: ['https://alice.example/'],
    entries: [],
    visibleEntries: [],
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
    entryForUrl: jest.fn(),
    toggleSelection: jest.fn(),
    selectAllVisible: jest.fn(),
    clearSelection: jest.fn(),
    clearMessage: jest.fn(),
    reset: jest.fn(),
    cancelOperation: jest.fn(),
    create: jest.fn(),
    upload: jest.fn(),
    rename: jest.fn(),
    copy: jest.fn().mockResolvedValue(undefined),
    move: jest.fn().mockResolvedValue(undefined),
    delete: jest.fn().mockResolvedValue(undefined),
    readText: jest.fn(),
    saveText: jest.fn(),
    downloadToCache: jest.fn(),
    listFolders: jest.fn().mockResolvedValue([]),
    ...rest,
  };
}

function makeLinxApp(
  overrides: Partial<LinxChatAppState> = {},
): LinxAppState {
  return {
    chat: makeAppState(overrides),
    files: makeFilesState(),
    podRoot: overrides.session ? 'https://alice.example/' : null,
    filesWorkflows: null,
    removeTemporaryFile: jest.fn().mockResolvedValue(undefined),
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

test('renders login screen when unauthenticated', async () => {
  mockedUseLinxApp.mockReturnValue(makeLinxApp());

  let renderer: ReactTestRenderer.ReactTestRenderer | undefined;
  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(<App />);
  });

  const loginText = renderer!.root.findAllByProps({
    children: 'Continue with LinX Cloud',
  });
  expect(loginText.length).toBeGreaterThan(0);
  await ReactTestRenderer.act(async () => {
    renderer!.unmount();
  });
});

test('renders chat screen after restore', async () => {
  mockedUseLinxApp.mockReturnValue(
    makeLinxApp({
      phase: 'ready',
      session: {
        issuerUrl: 'https://id.undefineds.co/',
        clientId: 'client',
        webId: 'https://alice.example/profile/card#me',
        accessToken: 'token',
        refreshToken: 'refresh',
        accessTokenExpirationDate: new Date(Date.now() + 60_000).toISOString(),
      },
      selectedThread: {
        id: 'thread-1',
        title: 'Saved Thread',
        createdAt: '1970-01-01T00:00:00.000Z',
        updatedAt: '1970-01-01T00:00:00.000Z',
      },
    }),
  );

  let renderer: ReactTestRenderer.ReactTestRenderer | undefined;
  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(<App />);
  });

  expect(renderer!.root.findByProps({ children: 'Saved Thread' })).toBeTruthy();
  expect(renderer!.root.findByProps({ children: 'Files' })).toBeTruthy();
  await ReactTestRenderer.act(async () => {
    renderer!.unmount();
  });
});

test('opens Files from the authenticated bottom tab', async () => {
  mockedUseLinxApp.mockReturnValue(
    makeLinxApp({
      phase: 'ready',
      session: {
        issuerUrl: 'https://id.undefineds.co/',
        clientId: 'client',
        webId: 'https://alice.example/profile/card#me',
        accessToken: 'token',
        refreshToken: 'refresh',
        accessTokenExpirationDate: new Date(
          Date.now() + 60_000,
        ).toISOString(),
      },
    }),
  );

  let renderer: ReactTestRenderer.ReactTestRenderer | undefined;
  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(<App />);
  });
  await ReactTestRenderer.act(async () => {
    renderer!.root
      .findByProps({ accessibilityLabel: 'Files, tab, 2 of 2' })
      .props.onPress();
  });

  expect(
    renderer!.root.findByProps({ children: 'This folder is empty' }),
  ).toBeTruthy();
  await ReactTestRenderer.act(async () => {
    renderer!.unmount();
  });
});

test('keeps preview cache until app cleanup but removes exported cache immediately', async () => {
  const entry: PodFileEntry = {
    id: 'https://alice.example/photo.png',
    url: 'https://alice.example/photo.png',
    name: 'photo.png',
    kind: 'resource',
    metadata: { mimeType: 'image/png', byteCount: 42 },
  };
  const localUri = 'file:///protected-cache/photo.png';
  const downloadToCache = jest.fn().mockResolvedValue(localUri);
  const removeTemporaryFile = jest.fn().mockResolvedValue(undefined);
  const files = makeFilesState({
    entries: [entry],
    visibleEntries: [entry],
    entryForUrl: jest.fn((url: string) =>
      url === entry.url ? entry : undefined,
    ),
    downloadToCache,
  });
  const app = makeLinxApp({
    phase: 'ready',
    session: {
      issuerUrl: 'https://id.undefineds.co/',
      clientId: 'client',
      webId: 'https://alice.example/profile/card#me',
      accessToken: 'token',
      refreshToken: 'refresh',
      accessTokenExpirationDate: new Date(
        Date.now() + 60_000,
      ).toISOString(),
    },
  });
  app.files = files;
  app.removeTemporaryFile = removeTemporaryFile;
  mockedUseLinxApp.mockReturnValue(app);
  const mockedPreview = previewCachedFile as jest.MockedFunction<
    typeof previewCachedFile
  >;
  const mockedExport = exportCachedFile as jest.MockedFunction<
    typeof exportCachedFile
  >;
  mockedPreview.mockClear();
  mockedExport.mockClear();

  let renderer: ReactTestRenderer.ReactTestRenderer | undefined;
  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(<App />);
  });
  await ReactTestRenderer.act(async () => {
    renderer!.root
      .findByProps({ accessibilityLabel: 'Files, tab, 2 of 2' })
      .props.onPress();
    await Promise.resolve();
  });
  await ReactTestRenderer.act(async () => {
    renderer!.root
      .findByProps({ accessibilityLabel: 'Open file photo.png' })
      .props.onPress();
    await Promise.resolve();
  });

  await ReactTestRenderer.act(async () => {
    pressableFor(
      renderer!.root.findByProps({ children: 'Preview' }),
    ).props.onPress();
    await Promise.resolve();
    await Promise.resolve();
  });
  expect(mockedPreview).toHaveBeenCalledWith(localUri, entry);
  expect(removeTemporaryFile).not.toHaveBeenCalled();

  await ReactTestRenderer.act(async () => {
    pressableFor(
      renderer!.root.findByProps({ children: 'Export' }),
    ).props.onPress();
    await Promise.resolve();
    await Promise.resolve();
  });
  expect(mockedExport).toHaveBeenCalledWith(localUri, entry);
  expect(removeTemporaryFile).toHaveBeenCalledTimes(1);
  expect(removeTemporaryFile).toHaveBeenCalledWith(localUri);

  await ReactTestRenderer.act(async () => {
    renderer!.unmount();
  });
});

test('chat composer sends entered text', async () => {
  const sendMessage = jest.fn().mockResolvedValue(undefined);
  mockedUseLinxApp.mockReturnValue(
    makeLinxApp({
      phase: 'ready',
      sendMessage,
      session: {
        issuerUrl: 'https://id.undefineds.co/',
        clientId: 'client',
        webId: 'https://alice.example/profile/card#me',
        accessToken: 'token',
        refreshToken: 'refresh',
        accessTokenExpirationDate: new Date(Date.now() + 60_000).toISOString(),
      },
    }),
  );

  let renderer: ReactTestRenderer.ReactTestRenderer | undefined;
  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(<App />);
  });

  await ReactTestRenderer.act(async () => {
    renderer!.root.findByProps({ testID: 'message-input' }).props.onChangeText('hello');
  });
  await ReactTestRenderer.act(async () => {
    renderer!.root.findByProps({ testID: 'send-button' }).props.onPress();
  });

  expect(sendMessage).toHaveBeenCalledWith('hello');
  await ReactTestRenderer.act(async () => {
    renderer!.unmount();
  });
});

test('new chat action clears the current selection through app state', async () => {
  const newChat = jest.fn().mockResolvedValue(undefined);
  mockedUseLinxApp.mockReturnValue(
    makeLinxApp({
      phase: 'ready',
      newChat,
      session: {
        issuerUrl: 'https://id.undefineds.co/',
        clientId: 'client',
        webId: 'https://alice.example/profile/card#me',
        accessToken: 'token',
        refreshToken: 'refresh',
        accessTokenExpirationDate: new Date(Date.now() + 60_000).toISOString(),
      },
      selectedThread: {
        id: 'thread-1',
        title: 'Saved Thread',
        createdAt: '1970-01-01T00:00:00.000Z',
        updatedAt: '1970-01-01T00:00:00.000Z',
      },
    }),
  );

  let renderer: ReactTestRenderer.ReactTestRenderer | undefined;
  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(<App />);
  });

  await ReactTestRenderer.act(async () => {
    renderer!.root.findByProps({ accessibilityLabel: 'New chat' }).props.onPress();
  });

  expect(newChat).toHaveBeenCalledTimes(1);
  await ReactTestRenderer.act(async () => {
    renderer!.unmount();
  });
});

test('error banner can be dismissed from chat screen', async () => {
  const clearError = jest.fn();
  mockedUseLinxApp.mockReturnValue(
    makeLinxApp({
      phase: 'ready',
      clearError,
      errorMessage: 'Cached Pod data is visible.',
      session: {
        issuerUrl: 'https://id.undefineds.co/',
        clientId: 'client',
        webId: 'https://alice.example/profile/card#me',
        accessToken: 'token',
        refreshToken: 'refresh',
        accessTokenExpirationDate: new Date(Date.now() + 60_000).toISOString(),
      },
    }),
  );

  let renderer: ReactTestRenderer.ReactTestRenderer | undefined;
  await ReactTestRenderer.act(async () => {
    renderer = ReactTestRenderer.create(<App />);
  });

  await ReactTestRenderer.act(async () => {
    renderer!.root.findByProps({ testID: 'dismiss-error-button' }).props.onPress();
  });

  expect(clearError).toHaveBeenCalledTimes(1);
  await ReactTestRenderer.act(async () => {
    renderer!.unmount();
  });
});
