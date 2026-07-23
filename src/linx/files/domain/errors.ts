import { isAuthExpiredError, LinxHTTPError } from '../../errors';
import { podFileErrorCopy } from '../copy';

export type PodFileErrorCode =
  | 'unauthorized'
  | 'forbidden'
  | 'missing'
  | 'conflict'
  | 'unsupportedProvider'
  | 'timeout'
  | 'offline'
  | 'cancelled'
  | 'validation'
  | 'invalidName'
  | 'outsidePod'
  | 'tooLarge'
  | 'invalidTextEncoding'
  | 'invalidJSON'
  | 'unsupportedOperation'
  | 'http';

const ERROR_MESSAGES: Record<PodFileErrorCode, string> = podFileErrorCopy;

export class PodFileError extends Error {
  constructor(
    readonly code: PodFileErrorCode,
    message = ERROR_MESSAGES[code],
    readonly status?: number,
    readonly maximumBytes?: number,
    options?: { cause?: unknown },
  ) {
    const detail =
      code === 'http' && status !== undefined
        ? podFileErrorCopy.httpStatus(message, status)
        : code === 'tooLarge' && maximumBytes !== undefined
          ? podFileErrorCopy.maximumSize(message, maximumBytes)
          : message;
    super(detail);
    this.name = 'PodFileError';
    if (options?.cause !== undefined) {
      (this as Error & { cause?: unknown }).cause = options.cause;
    }
  }
}

export function podFileErrorForStatus(
  status: number,
  responseBody = '',
): PodFileError {
  const httpError = new LinxHTTPError(
    podFileErrorCopy.requestFailed(status),
    status,
    responseBody,
  );
  return mapPodFileError(httpError);
}

export function mapPodFileError(error: unknown): PodFileError {
  if (error instanceof PodFileError) {
    return error;
  }

  if (error instanceof LinxHTTPError) {
    switch (error.status) {
      case 401:
        return new PodFileError(
          'unauthorized',
          undefined,
          error.status,
          undefined,
          {
            cause: error,
          },
        );
      case 403:
        return new PodFileError(
          'forbidden',
          undefined,
          error.status,
          undefined,
          {
            cause: error,
          },
        );
      case 404:
        return new PodFileError('missing', undefined, error.status, undefined, {
          cause: error,
        });
      case 409:
      case 412:
        return new PodFileError(
          'conflict',
          undefined,
          error.status,
          undefined,
          {
            cause: error,
          },
        );
      default:
        return new PodFileError('http', undefined, error.status, undefined, {
          cause: error,
        });
    }
  }

  if (isAuthExpiredError(error)) {
    return new PodFileError('unauthorized', undefined, undefined, undefined, {
      cause: error,
    });
  }

  const nativeCode =
    typeof error === 'object' && error !== null && 'code' in error
      ? String(error.code).toUpperCase()
      : '';
  if (nativeCode === 'E_CANCELLED') {
    return new PodFileError('cancelled', undefined, undefined, undefined, {
      cause: error,
    });
  }
  if (nativeCode === 'E_TIMEOUT') {
    return new PodFileError('timeout', undefined, undefined, undefined, {
      cause: error,
    });
  }
  if (
    nativeCode === 'E_VALIDATION' ||
    nativeCode === 'E_FILE' ||
    nativeCode === 'E_DUPLICATE_REQUEST'
  ) {
    return new PodFileError('validation', undefined, undefined, undefined, {
      cause: error,
    });
  }

  if (isAbortError(error)) {
    return new PodFileError('cancelled', undefined, undefined, undefined, {
      cause: error,
    });
  }

  const message = error instanceof Error ? error.message.toLowerCase() : '';
  if (
    (error instanceof Error && error.name === 'TimeoutError') ||
    message.includes('timeout') ||
    message.includes('timed out')
  ) {
    return new PodFileError('timeout', undefined, undefined, undefined, {
      cause: error,
    });
  }

  return new PodFileError('offline', undefined, undefined, undefined, {
    cause: error,
  });
}

function isAbortError(error: unknown): boolean {
  return (
    (error instanceof Error && error.name === 'AbortError') ||
    (typeof error === 'object' &&
      error !== null &&
      'code' in error &&
      error.code === 'ABORT_ERR')
  );
}
