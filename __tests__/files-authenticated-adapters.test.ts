import {
  AuthenticatedFilePodTransport,
  AuthenticatedPodFileTransfer,
} from '../src/linx/files/data';
import { PodClient } from '../src/linx/pod/client';
import type { TokenProvider } from '../src/linx/types';
import { podFileTransfer } from '../src/linx/files/native/PodFileTransfer';

jest.mock('../src/linx/files/native/PodFileTransfer', () => ({
  podFileTransfer: {
    cancel: jest.fn(),
    clearTemporaryFiles: jest.fn().mockResolvedValue(0),
    download: jest.fn(),
    onProgress: jest.fn(() => ({ remove: jest.fn() })),
    removeTemporaryFile: jest.fn().mockResolvedValue(true),
    upload: jest.fn(),
  },
}));

const nativeTransfer = podFileTransfer as jest.Mocked<
  typeof podFileTransfer
>;

function tokenProvider(): jest.Mocked<TokenProvider> {
  return {
    getAccessToken: jest.fn().mockResolvedValue('token'),
    expireSession: jest.fn().mockResolvedValue(undefined),
  };
}

function downloadRequest() {
  return {
    requestId: 'download-1',
    podRootUrl: 'https://pod.example/alice/',
    url: 'https://pod.example/alice/report.pdf',
    suggestedName: 'report.pdf',
  };
}

function uploadRequest() {
  return {
    requestId: 'upload-1',
    podRootUrl: 'https://pod.example/alice/',
    url: 'https://pod.example/alice/report.pdf',
    candidate: {
      localUri: 'file:///private/report.pdf',
      name: 'report.pdf',
    },
  };
}

beforeEach(() => {
  jest.clearAllMocks();
});

test('validates transfer URL and Destination before requesting a token', async () => {
  const provider = tokenProvider();
  const transfer = new AuthenticatedPodFileTransfer(
    provider,
    'https://pod.example/alice/',
  );

  await expect(
    transfer.download({
      ...downloadRequest(),
      url: 'https://attacker.example/report.pdf',
    }),
  ).rejects.toThrow('same origin');
  await expect(
    transfer.upload({
      ...uploadRequest(),
      headers: {
        Destination: 'https://pod.example/bob/report.pdf',
      },
    }),
  ).rejects.toThrow('outside');

  expect(provider.getAccessToken).not.toHaveBeenCalled();
  expect(nativeTransfer.download).not.toHaveBeenCalled();
  expect(nativeTransfer.upload).not.toHaveBeenCalled();
});

test('refreshes exactly once after a native 401', async () => {
  const provider = tokenProvider();
  const transfer = new AuthenticatedPodFileTransfer(
    provider,
    'https://pod.example/alice/',
  );
  nativeTransfer.download
    .mockResolvedValueOnce({
      status: 401,
      headers: [],
      finalUrl: downloadRequest().url,
      bytesTransferred: 0,
    })
    .mockResolvedValueOnce({
      status: 200,
      headers: [],
      finalUrl: downloadRequest().url,
      localUri: 'file:///cache/report.pdf',
      bytesTransferred: 10,
    });

  await expect(transfer.download(downloadRequest())).resolves.toEqual({
    status: 200,
    headers: {},
    localUri: 'file:///cache/report.pdf',
  });
  expect(provider.getAccessToken).toHaveBeenNthCalledWith(1, false);
  expect(provider.getAccessToken).toHaveBeenNthCalledWith(2, true);
  expect(provider.expireSession).not.toHaveBeenCalled();
});

test('expires only after the second 401 and keeps a 403 session', async () => {
  const provider = tokenProvider();
  const transfer = new AuthenticatedPodFileTransfer(
    provider,
    'https://pod.example/alice/',
  );
  nativeTransfer.upload
    .mockResolvedValueOnce({
      status: 401,
      headers: [],
      finalUrl: uploadRequest().url,
      bytesTransferred: 0,
    })
    .mockResolvedValueOnce({
      status: 401,
      headers: [],
      finalUrl: uploadRequest().url,
      bytesTransferred: 0,
    });

  await expect(transfer.upload(uploadRequest())).resolves.toMatchObject({
    status: 401,
  });
  expect(provider.expireSession).toHaveBeenCalledTimes(1);

  provider.expireSession.mockClear();
  nativeTransfer.upload.mockResolvedValueOnce({
    status: 403,
    headers: [],
    finalUrl: uploadRequest().url,
    bytesTransferred: 0,
  });
  await expect(transfer.upload(uploadRequest())).resolves.toMatchObject({
    status: 403,
  });
  expect(provider.expireSession).not.toHaveBeenCalled();
});

test('preserves GET response bytes for strict text decoding', async () => {
  const arrayBuffer = new Uint8Array([0x66, 0x6f, 0x80]).buffer;
  const response = {
    status: 200,
    statusText: 'OK',
    headers: new Headers({ 'Content-Type': 'text/plain' }),
    arrayBuffer: jest.fn().mockResolvedValue(arrayBuffer),
    text: jest.fn(),
  } as unknown as Response;
  const client = {
    request: jest.fn().mockResolvedValue(response),
  } as unknown as PodClient;
  const transport = new AuthenticatedFilePodTransport(
    client,
    'https://pod.example/alice/',
  );

  await expect(
    transport.send({
      url: 'https://pod.example/alice/notes.txt',
      method: 'GET',
    }),
  ).resolves.toMatchObject({
    status: 200,
    bodyBytes: new Uint8Array([0x66, 0x6f, 0x80]),
  });
  expect(response.arrayBuffer).toHaveBeenCalledTimes(1);
  expect(response.text).not.toHaveBeenCalled();
});
