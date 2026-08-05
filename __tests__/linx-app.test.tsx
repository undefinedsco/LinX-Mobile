import { act, renderHook } from '@testing-library/react-native';
import { LinxAuthController } from '../src/linx/auth/oidc';
import { useLinxChatApp } from '../src/linx/chat/useLinxChatApp';
import { PodFileRepository } from '../src/linx/files/data';
import { podFileTransfer } from '../src/linx/files/native/PodFileTransfer';
import { useFilesExperience } from '../src/linx/files/state';
import { PodClient } from '../src/linx/pod/client';
import { PodChatRepository } from '../src/linx/pod/repository';
import { useLinxApp } from '../src/linx/app/useLinxApp';

const mockAuthController = {
  getAccessToken: jest.fn().mockResolvedValue('token'),
  expireSession: jest.fn().mockResolvedValue(undefined),
  logout: jest.fn().mockResolvedValue(undefined),
};
const mockChatLogout = jest.fn().mockResolvedValue(undefined);
const mockCancelChatSend = jest.fn();
const mockFilesReset = jest.fn();
const mockPodClient = {
  cancelAllRequests: jest.fn(),
};
const mockChatState = {
  phase: 'ready',
  session: {
    issuerUrl: 'https://id.example/',
    clientId: 'client',
    webId: 'https://pod.example/alice/profile/card#me',
    accessToken: 'token',
    refreshToken: 'refresh',
    accessTokenExpirationDate: '2099-01-01T00:00:00.000Z',
    storageCandidates: ['https://pod.example/alice/'],
    selectedPodRootUri: 'https://pod.example/alice/',
    storageBindingSource: 'solid-storage',
  },
  logout: mockChatLogout,
  cancelSend: mockCancelChatSend,
};
const mockFilesState = {
  reset: mockFilesReset,
};

jest.mock('../src/linx/auth/oidc', () => ({
  LinxAuthController: jest.fn(() => mockAuthController),
}));
jest.mock('../src/linx/chat/useLinxChatApp', () => ({
  useLinxChatApp: jest.fn(() => mockChatState),
}));
jest.mock('../src/linx/pod/client', () => ({
  PodClient: jest.fn(() => mockPodClient),
}));
jest.mock('../src/linx/pod/repository', () => ({
  PodChatRepository: jest.fn(),
}));
jest.mock('../src/linx/files/data', () => ({
  AuthenticatedFilePodTransport: jest.fn(),
  AuthenticatedPodFileTransfer: jest.fn(),
  PodFileRepository: jest.fn(),
  FilesScopeService: jest.fn(),
  FavoriteService: jest.fn(),
  FilesSceneStore: jest.fn(),
  ProposalService: jest.fn(),
  SidecarService: jest.fn(),
  SourceImportService: jest.fn(),
  ApprovalSubscriptionService: jest.fn(),
  StructuredResourceService: jest.fn(),
  StructuredViewStateStore: jest.fn(),
}));
jest.mock('../src/linx/files/state', () => ({
  useFilesExperience: jest.fn(() => mockFilesState),
}));
jest.mock('../src/linx/files/native/PodFileTransfer', () => ({
  podFileTransfer: {
    clearTemporaryFiles: jest.fn().mockResolvedValue(0),
    removeTemporaryFile: jest.fn().mockResolvedValue(true),
  },
}));

test('shares one auth service and resets Files before global logout', async () => {
  const { result, unmount } = await renderHook(() => useLinxApp());

  const authInstance = mockAuthController;
  const podClientInstance = mockPodClient;
  const chatRepositoryInstance = (PodChatRepository as jest.Mock).mock
    .instances[0];

  expect(LinxAuthController).toHaveBeenCalledTimes(1);
  expect(PodClient).toHaveBeenCalledWith(authInstance);
  expect(PodChatRepository).toHaveBeenCalledWith(podClientInstance);
  expect(useLinxChatApp).toHaveBeenCalledWith({
    authController: authInstance,
    repository: chatRepositoryInstance,
  });
  expect(PodFileRepository).toHaveBeenCalledWith(
    expect.objectContaining({
      podRootUrl: 'https://pod.example/alice/',
    }),
  );
  expect(useFilesExperience).toHaveBeenCalledWith(
    expect.objectContaining({
      podRoot: 'https://pod.example/alice/',
      session: mockChatState.session,
    }),
  );

  mockFilesReset.mockClear();
  mockChatLogout.mockClear();
  mockCancelChatSend.mockClear();
  mockPodClient.cancelAllRequests.mockClear();
  jest.mocked(podFileTransfer.clearTemporaryFiles).mockClear();
  await act(async () => {
    await result.current.chat.logout();
  });

  expect(mockCancelChatSend).toHaveBeenCalledTimes(1);
  expect(mockPodClient.cancelAllRequests).toHaveBeenCalledTimes(1);
  expect(mockFilesReset).toHaveBeenCalledTimes(1);
  expect(podFileTransfer.clearTemporaryFiles).toHaveBeenCalledTimes(1);
  expect(mockChatLogout).toHaveBeenCalledTimes(1);
  unmount();
});
