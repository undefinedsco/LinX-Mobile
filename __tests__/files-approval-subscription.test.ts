import {ApprovalSubscriptionService} from '../src/linx/files/data/ApprovalSubscriptionService';
import type {PodClient} from '../src/linx/pod/client';

class FakeSocket {
  onopen: (() => void) | null = null;
  onmessage: ((event: {data?: unknown}) => void) | null = null;
  onerror: (() => void) | null = null;
  onclose: (() => void) | null = null;
  close = jest.fn();
}

afterEach(() => {
  jest.useRealTimers();
});

test('shares one physical approval subscription across visible listeners', async () => {
  jest.useFakeTimers();
  const request = jest.fn().mockResolvedValue({
    ok: true,
    status: 201,
    json: jest.fn().mockResolvedValue({
      receiveFrom: 'wss://pod.example/.notifications/socket/files-1',
    }),
  });
  const socket = new FakeSocket();
  const socketFactory = jest.fn().mockReturnValue(socket);
  const service = new ApprovalSubscriptionService(
    'https://pod.example/alice/',
    {request} as unknown as PodClient,
    socketFactory,
  );
  const first = jest.fn();
  const second = jest.fn();

  const releaseFirst = service.acquire(first);
  const releaseSecond = service.acquire(second);
  await Promise.resolve();
  await Promise.resolve();
  await Promise.resolve();

  expect(request).toHaveBeenCalledTimes(1);
  expect(request.mock.calls[0][0]).toBe(
    'https://pod.example/.notifications/WebSocketChannel2023/',
  );
  expect(JSON.parse(request.mock.calls[0][1].body)).toMatchObject({
    topic: 'https://pod.example/alice/.data/approvals/files/',
    type: 'http://www.w3.org/ns/solid/notifications#WebSocketChannel2023',
  });
  expect(socketFactory).toHaveBeenCalledWith(
    'wss://pod.example/.notifications/socket/files-1',
  );

  socket.onmessage?.({data: '{"type":"Update"}'});
  jest.advanceTimersByTime(100);
  expect(first).toHaveBeenCalledTimes(1);
  expect(second).toHaveBeenCalledTimes(1);

  releaseFirst();
  expect(socket.close).not.toHaveBeenCalled();
  releaseSecond();
  expect(socket.close).toHaveBeenCalledWith(1000, 'Files hidden');
});
