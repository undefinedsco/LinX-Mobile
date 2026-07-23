export function trimTrailingSlash(value: string): string {
  return value.replace(/\/+$/, '');
}

export function ensureTrailingSlash(value: string): string {
  return value.endsWith('/') ? value : `${value}/`;
}

export function makeUUID(): string {
  const cryptoObject = (
    globalThis as unknown as {
      crypto?: {
        randomUUID?: () => string;
        getRandomValues?: (array: Uint8Array) => Uint8Array;
      };
    }
  ).crypto;

  if (typeof cryptoObject?.randomUUID === 'function') {
    return cryptoObject.randomUUID();
  }

  const bytes = new Uint8Array(16);
  if (typeof cryptoObject?.getRandomValues === 'function') {
    cryptoObject.getRandomValues(bytes);
  } else {
    for (let index = 0; index < bytes.length; index += 1) {
      bytes[index] = Math.floor(Math.random() * 256);
    }
  }

  bytes[6] = (bytes[6] % 16) + 64;
  bytes[8] = (bytes[8] % 64) + 128;

  const hex = Array.from(bytes, byte => byte.toString(16).padStart(2, '0'));
  return [
    hex.slice(0, 4).join(''),
    hex.slice(4, 6).join(''),
    hex.slice(6, 8).join(''),
    hex.slice(8, 10).join(''),
    hex.slice(10, 16).join(''),
  ].join('-');
}

export function isAbortError(error: unknown): boolean {
  if (typeof error !== 'object' || error === null) {
    return false;
  }
  const maybeError = error as { name?: unknown; message?: unknown };
  return (
    maybeError.name === 'AbortError' ||
    String(maybeError.message ?? '').toLowerCase().includes('aborted')
  );
}

export function requestInputToUrl(input: Parameters<typeof fetch>[0]): string {
  if (typeof input === 'string') {
    return input;
  }
  if (input instanceof URL) {
    return input.toString();
  }
  if (typeof Request !== 'undefined' && input instanceof Request) {
    return input.url;
  }
  return String(input);
}

export function withTimeoutSignal(
  timeoutMs: number,
  ...signals: Array<AbortSignal | undefined>
): {
  signal: AbortSignal;
  didTimeout: () => boolean;
  cleanup: () => void;
} {
  const controller = new AbortController();
  let timedOut = false;
  const timeout = setTimeout(() => {
    if (controller.signal.aborted) {
      return;
    }
    timedOut = true;
    controller.abort();
  }, timeoutMs);
  const abort = () => controller.abort();

  if (signals.some(signal => signal?.aborted)) {
    controller.abort();
  } else {
    signals.forEach(signal =>
      signal?.addEventListener('abort', abort, { once: true }),
    );
  }

  return {
    signal: controller.signal,
    didTimeout: () => timedOut,
    cleanup: () => {
      clearTimeout(timeout);
      signals.forEach(signal =>
        signal?.removeEventListener('abort', abort),
      );
    },
  };
}
