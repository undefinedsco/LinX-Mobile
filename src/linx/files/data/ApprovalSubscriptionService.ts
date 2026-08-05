import {
  createFilesWebSocketSubscriptionRequest,
  filesApprovalSubscriptionDescriptor,
  parseFilesWebSocketSubscriptionResponse,
} from '../contract';
import type {PodClient} from '../../pod/client';

type InvalidationListener = () => void | Promise<void>;

interface FilesNotificationSocket {
  onopen: (() => void) | null;
  onmessage: ((event: {data?: unknown}) => void) | null;
  onerror: (() => void) | null;
  onclose: (() => void) | null;
  close(code?: number, reason?: string): void;
}

type FilesNotificationSocketFactory = (uri: string) => FilesNotificationSocket;

/**
 * Owns at most one physical approval subscription. Callers lease it only while
 * Files is visible; notifications invalidate local views and never carry file
 * content or claim general resource real-time sync.
 */
export class ApprovalSubscriptionService {
  private readonly listeners = new Set<InvalidationListener>();
  private generation = 0;
  private socket: FilesNotificationSocket | null = null;
  private requestController: AbortController | null = null;
  private reconnectTimer: ReturnType<typeof setTimeout> | null = null;
  private invalidationTimer: ReturnType<typeof setTimeout> | null = null;
  private reconnectAttempt = 0;

  constructor(
    private readonly podRootUri: string,
    private readonly client: PodClient,
    private readonly socketFactory: FilesNotificationSocketFactory = uri =>
      new WebSocket(uri) as unknown as FilesNotificationSocket,
  ) {}

  acquire(listener: InvalidationListener): () => void {
    this.listeners.add(listener);
    if (this.listeners.size === 1) this.start();
    let released = false;
    return () => {
      if (released) return;
      released = true;
      this.listeners.delete(listener);
      if (this.listeners.size === 0) this.stop();
    };
  }

  invalidateNow(): void {
    this.publishInvalidation();
  }

  private start(): void {
    const generation = ++this.generation;
    this.reconnectAttempt = 0;
    this.connect(generation).catch(() => undefined);
  }

  private stop(): void {
    this.generation += 1;
    this.requestController?.abort();
    this.requestController = null;
    if (this.reconnectTimer) clearTimeout(this.reconnectTimer);
    this.reconnectTimer = null;
    if (this.invalidationTimer) clearTimeout(this.invalidationTimer);
    this.invalidationTimer = null;
    const socket = this.socket;
    this.socket = null;
    socket?.close(1000, 'Files hidden');
  }

  private async connect(generation: number): Promise<void> {
    if (!this.isCurrent(generation)) return;
    const descriptor = filesApprovalSubscriptionDescriptor(this.podRootUri);
    const endpoint = new URL(descriptor.subscriptionEndpointUri);
    if (endpoint.origin !== new URL(this.podRootUri).origin) return;
    const controller = new AbortController();
    this.requestController = controller;
    try {
      const response = await this.client.request(descriptor.subscriptionEndpointUri, {
        method: 'POST',
        headers: {
          Accept: 'application/ld+json',
          'Content-Type': 'application/ld+json',
          'X-Request-ID': `files-approval-${Date.now()}`,
        },
        body: JSON.stringify(
          createFilesWebSocketSubscriptionRequest(descriptor.topicUri),
        ),
        signal: controller.signal,
      });
      if (!response.ok) {
        throw new Error(`Files approval subscription failed (${response.status}).`);
      }
      const parsed = parseFilesWebSocketSubscriptionResponse(
        await response.json().catch(() => null),
      );
      if (!parsed) throw new Error('Files approval subscription response was invalid.');
      if (!this.isCurrent(generation)) return;
      const socket = this.socketFactory(parsed.receiveFrom);
      this.socket = socket;
      socket.onopen = () => {
        if (this.isCurrent(generation)) this.reconnectAttempt = 0;
      };
      socket.onmessage = () => {
        if (this.isCurrent(generation)) this.scheduleInvalidation();
      };
      socket.onerror = () => {
        // onclose owns reconnection; unsupported subscriptions remain optional.
      };
      socket.onclose = () => {
        if (this.socket === socket) this.socket = null;
        if (this.isCurrent(generation)) this.scheduleReconnect(generation);
      };
    } catch {
      if (this.isCurrent(generation) && !controller.signal.aborted) {
        this.scheduleReconnect(generation);
      }
    } finally {
      if (this.requestController === controller) this.requestController = null;
    }
  }

  private scheduleReconnect(generation: number): void {
    if (this.reconnectTimer || !this.isCurrent(generation)) return;
    const delay = Math.min(30_000, 1_000 * 2 ** Math.min(this.reconnectAttempt, 5));
    this.reconnectAttempt += 1;
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = null;
      this.connect(generation).catch(() => undefined);
    }, delay);
  }

  private scheduleInvalidation(): void {
    if (this.invalidationTimer) return;
    this.invalidationTimer = setTimeout(() => {
      this.invalidationTimer = null;
      this.publishInvalidation();
    }, 100);
  }

  private publishInvalidation(): void {
    for (const listener of this.listeners) {
      Promise.resolve(listener()).catch(() => undefined);
    }
  }

  private isCurrent(generation: number): boolean {
    return generation === this.generation && this.listeners.size > 0;
  }
}
