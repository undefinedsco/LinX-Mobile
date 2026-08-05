import {Platform} from 'react-native';
import {
  errorCodes,
  pickDirectory,
  releaseSecureAccess,
} from '@react-native-documents/picker';
import {
  DocumentActionCancelledError,
  pickUploadDirectoryCandidates,
  releaseUploadCandidateAccess,
} from '../src/linx/files/platform/documentActions';
import {podFileTransfer} from '../src/linx/files/native/PodFileTransfer';

jest.mock('@react-native-documents/picker', () => ({
  errorCodes: {OPERATION_CANCELED: 'OPERATION_CANCELED'},
  isErrorWithCode: (error: unknown) =>
    typeof error === 'object' && error !== null && 'code' in error,
  pick: jest.fn(),
  pickDirectory: jest.fn(),
  releaseSecureAccess: jest.fn().mockResolvedValue(undefined),
  saveDocuments: jest.fn(),
}));

jest.mock('@react-native-documents/viewer', () => ({
  viewDocument: jest.fn(),
}));

jest.mock('../src/linx/files/native/PodFileTransfer', () => ({
  podFileTransfer: {
    enumerateDirectory: jest.fn(),
  },
}));

const mockedPickDirectory = pickDirectory as jest.MockedFunction<typeof pickDirectory>;
const mockedReleaseSecureAccess = releaseSecureAccess as jest.MockedFunction<
  typeof releaseSecureAccess
>;
const mockedTransfer = podFileTransfer as jest.Mocked<typeof podFileTransfer>;

beforeEach(() => {
  jest.clearAllMocks();
});

test('enumerates a picked directory and retains its access scope for the batch', async () => {
  mockedPickDirectory.mockResolvedValue({uri: 'file:///picked/Folder'} as never);
  mockedTransfer.enumerateDirectory.mockResolvedValue([
    {
      localUri: 'file:///picked/Folder/Nested/note.md',
      relativePath: 'Folder/Nested/note.md',
      name: 'note.md',
      mimeType: 'text/markdown',
      byteCount: 12,
    },
  ]);

  await expect(pickUploadDirectoryCandidates()).resolves.toEqual([
    {
      localUri: 'file:///picked/Folder/Nested/note.md',
      relativePath: 'Folder/Nested/note.md',
      accessScopeUri: 'file:///picked/Folder',
      name: 'note.md',
      mimeType: 'text/markdown',
      byteCount: 12,
    },
  ]);
  expect(mockedTransfer.enumerateDirectory).toHaveBeenCalledWith(
    'file:///picked/Folder',
  );
});

test('maps directory picker cancellation to the Files cancellation error', async () => {
  mockedPickDirectory.mockRejectedValue({code: errorCodes.OPERATION_CANCELED});

  await expect(pickUploadDirectoryCandidates()).rejects.toBeInstanceOf(
    DocumentActionCancelledError,
  );
  expect(mockedTransfer.enumerateDirectory).not.toHaveBeenCalled();
});

test('releases each iOS directory access scope once after upload', async () => {
  Object.defineProperty(Platform, 'OS', {configurable: true, value: 'ios'});

  await releaseUploadCandidateAccess([
    {localUri: 'file:///a', name: 'a', accessScopeUri: 'file:///Folder'},
    {localUri: 'file:///b', name: 'b', accessScopeUri: 'file:///Folder'},
    {localUri: 'file:///c', name: 'c', accessScopeUri: 'file:///Other'},
  ]);

  expect(mockedReleaseSecureAccess).toHaveBeenCalledWith([
    'file:///Folder',
    'file:///Other',
  ]);
});
