import { PodClient } from '../src/linx/pod/client';
import { LINX_CONTRACT } from '../src/linx/contract';
import type { TokenProvider } from '../src/linx/types';

function response(
  status: number,
  options: { body?: string; redirected?: boolean; url?: string } = {},
): Response {
  return {
    status,
    ok: status >= 200 && status < 300,
    statusText: String(status),
    redirected: options.redirected ?? false,
    url: options.url ?? 'https://pod.example/alice/file.txt',
    text: jest.fn().mockResolvedValue(options.body ?? ''),
  } as unknown as Response;
}

function tokenProvider(): jest.Mocked<TokenProvider> {
  return {
    getAccessToken: jest.fn().mockResolvedValue('access-token'),
    expireSession: jest.fn().mockResolvedValue(undefined),
  };
}

afterEach(() => {
  jest.useRealTimers();
  jest.restoreAllMocks();
});

test('rejects an out-of-scope URL before requesting a token', async () => {
  const provider = tokenProvider();
  const client = new PodClient(provider);
  const fetchMock = jest
    .spyOn(globalThis, 'fetch')
    .mockResolvedValue(response(200));

  await expect(
    client.request(
      'https://attacker.example/file.txt',
      { method: 'GET' },
      { podRoot: 'https://pod.example/alice/' },
    ),
  ).rejects.toThrow('same origin');

  expect(provider.getAccessToken).not.toHaveBeenCalled();
  expect(fetchMock).not.toHaveBeenCalled();
});

test('rejects raw traversal before URL normalization and token access', async () => {
  const provider = tokenProvider();
  const client = new PodClient(provider);
  const fetchMock = jest
    .spyOn(globalThis, 'fetch')
    .mockResolvedValue(response(200));

  await expect(
    client.request(
      'https://pod.example/alice/folder/../file.txt',
      { method: 'GET' },
      { podRoot: 'https://pod.example/alice/' },
    ),
  ).rejects.toThrow('traversal');

  expect(provider.getAccessToken).not.toHaveBeenCalled();
  expect(fetchMock).not.toHaveBeenCalled();
});

test('rejects an out-of-scope Destination before requesting a token', async () => {
  const provider = tokenProvider();
  const client = new PodClient(provider);
  jest.spyOn(globalThis, 'fetch').mockResolvedValue(response(200));

  await expect(
    client.request(
      'https://pod.example/alice/file.txt',
      {
        method: 'MOVE',
        headers: { Destination: 'https://pod.example/bob/file.txt' },
      },
      { podRoot: 'https://pod.example/alice/' },
    ),
  ).rejects.toThrow('outside');

  expect(provider.getAccessToken).not.toHaveBeenCalled();
});

test('refreshes exactly once on 401 and disables redirects', async () => {
  const provider = tokenProvider();
  const client = new PodClient(provider);
  const fetchMock = jest
    .spyOn(globalThis, 'fetch')
    .mockResolvedValueOnce(
      response(401, { url: 'https://pod.example/alice/file.txt' }),
    )
    .mockResolvedValueOnce(
      response(200, { url: 'https://pod.example/alice/file.txt' }),
    );

  await expect(
    client.request(
      'https://pod.example/alice/file.txt',
      { method: 'GET' },
      { podRoot: 'https://pod.example/alice/' },
    ),
  ).resolves.toMatchObject({ status: 200 });

  expect(provider.getAccessToken).toHaveBeenNthCalledWith(1, false);
  expect(provider.getAccessToken).toHaveBeenNthCalledWith(2, true);
  expect(fetchMock.mock.calls[0][1]).toMatchObject({ redirect: 'manual' });
  expect(provider.expireSession).not.toHaveBeenCalled();
});

test('expires the session after a second 401 but not on 403', async () => {
  const provider = tokenProvider();
  const client = new PodClient(provider);
  jest
    .spyOn(globalThis, 'fetch')
    .mockResolvedValueOnce(
      response(401, { url: 'https://pod.example/alice/file.txt' }),
    )
    .mockResolvedValueOnce(
      response(401, { url: 'https://pod.example/alice/file.txt' }),
    );

  await expect(
    client.request(
      'https://pod.example/alice/file.txt',
      { method: 'GET' },
      { podRoot: 'https://pod.example/alice/' },
    ),
  ).resolves.toMatchObject({ status: 401 });
  expect(provider.expireSession).toHaveBeenCalledTimes(1);

  provider.expireSession.mockClear();
  jest
    .spyOn(globalThis, 'fetch')
    .mockResolvedValue(
      response(403, { url: 'https://pod.example/alice/file.txt' }),
    );
  await expect(
    client.request(
      'https://pod.example/alice/file.txt',
      { method: 'GET' },
      { podRoot: 'https://pod.example/alice/' },
    ),
  ).resolves.toMatchObject({ status: 403 });
  expect(provider.expireSession).not.toHaveBeenCalled();
});

test('rejects redirect responses', async () => {
  const provider = tokenProvider();
  const client = new PodClient(provider);
  jest.spyOn(globalThis, 'fetch').mockResolvedValue(
    response(302, {
      url: 'https://pod.example/alice/file.txt',
    }),
  );

  await expect(
    client.request(
      'https://pod.example/alice/file.txt',
      { method: 'GET' },
      { podRoot: 'https://pod.example/alice/' },
    ),
  ).rejects.toThrow('redirect was rejected');
});

test('cancels every in-flight Pod request at the app boundary', async () => {
  const provider = tokenProvider();
  const client = new PodClient(provider);
  let requestSignal: AbortSignal | undefined;
  let resolveFetch: ((value: Response) => void) | undefined;
  jest.spyOn(globalThis, 'fetch').mockImplementation(
    (_url, init) =>
      new Promise(resolve => {
        requestSignal = init?.signal ?? undefined;
        resolveFetch = resolve;
      }),
  );

  const pending = client.request(
    'https://pod.example/alice/file.txt',
    { method: 'GET' },
    { podRoot: 'https://pod.example/alice/' },
  );
  await Promise.resolve();
  await Promise.resolve();
  client.cancelAllRequests();

  expect(requestSignal?.aborted).toBe(true);
  resolveFetch?.(
    response(200, { url: 'https://pod.example/alice/file.txt' }),
  );
  await expect(pending).resolves.toMatchObject({ status: 200 });
});

test('distinguishes a Pod request deadline from user cancellation', async () => {
  jest.useFakeTimers();
  const provider = tokenProvider();
  const client = new PodClient(provider);
  jest.spyOn(globalThis, 'fetch').mockImplementation((_url, init) => {
    return new Promise((_resolve, reject) => {
      const rejectAborted = () => {
        const error = new Error('aborted');
        error.name = 'AbortError';
        reject(error);
      };
      if (init?.signal?.aborted) {
        rejectAborted();
      } else {
        init?.signal?.addEventListener('abort', rejectAborted, { once: true });
      }
    });
  });

  const pending = client.request(
    'https://pod.example/alice/file.txt',
    { method: 'GET' },
    { podRoot: 'https://pod.example/alice/' },
  );
  jest.advanceTimersByTime(LINX_CONTRACT.podRequestTimeoutMs);

  await expect(pending).rejects.toMatchObject({ name: 'TimeoutError' });
});
