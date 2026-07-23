import { LINX_CONTRACT } from '../contract';
import { LinxAppError, LinxHTTPError } from '../errors';
import type { TokenProvider } from '../types';
import { withTimeoutSignal } from '../utils';
import { assertPodScopedUrl } from './urlSecurity';

export interface SPARQLValue {
  type?: string;
  value: string;
  datatype?: string;
}

export interface SPARQLQueryResponse {
  results: {
    bindings: Array<Record<string, SPARQLValue>>;
  };
}

export interface PodRequestScope {
  podRoot: string;
}

export class PodClient {
  private readonly pendingRequests = new Set<AbortController>();

  constructor(private readonly tokenProvider: TokenProvider) {}

  cancelAllRequests(): void {
    for (const controller of this.pendingRequests) {
      controller.abort();
    }
    this.pendingRequests.clear();
  }

  async head(url: string): Promise<boolean> {
    const response = await this.request(url, {
      method: 'HEAD',
    });

    if (response.ok) {
      return true;
    }
    if (response.status === 404) {
      return false;
    }

    const detail = await response.text().catch(() => response.statusText);
    throw new LinxHTTPError(
      `Pod HEAD request failed (${response.status}): ${detail}`,
      response.status,
      detail,
    );
  }

  async putContainer(url: string): Promise<void> {
    await this.expectSuccess(
      url,
      {
        method: 'PUT',
        headers: {
          'Content-Type': 'text/turtle',
          Link: '<http://www.w3.org/ns/ldp#BasicContainer>; rel="type"',
        },
        body: '<> a <http://www.w3.org/ns/ldp#BasicContainer> .',
      },
      'Pod container PUT',
    );
  }

  async putResource(url: string, turtle: string): Promise<void> {
    await this.expectSuccess(
      url,
      {
        method: 'PUT',
        headers: {
          'Content-Type': 'text/turtle',
        },
        body: turtle,
      },
      'Pod resource PUT',
    );
  }

  async patch(url: string, sparql: string): Promise<void> {
    await this.expectSuccess(
      url,
      {
        method: 'PATCH',
        headers: {
          'Content-Type': 'application/sparql-update',
        },
        body: sparql,
      },
      'Pod PATCH',
    );
  }

  async query(endpoint: string, sparql: string): Promise<SPARQLQueryResponse> {
    const data = await this.expectSuccess(
      endpoint,
      {
        method: 'POST',
        headers: {
          'Content-Type': 'application/sparql-query',
          Accept: 'application/sparql-results+json',
        },
        body: sparql,
      },
      'Pod SPARQL query',
    );

    try {
      return JSON.parse(data) as SPARQLQueryResponse;
    } catch {
      throw new LinxAppError('Pod SPARQL response was not valid JSON.');
    }
  }

  private async expectSuccess(
    url: string,
    init: RequestInit,
    label: string,
  ): Promise<string> {
    const response = await this.request(url, init);
    const text = await response.text().catch(() => '');
    if (response.ok) {
      return text;
    }

    throw new LinxHTTPError(
      `${label} failed (${response.status}): ${text || response.statusText}`,
      response.status,
      text || response.statusText,
    );
  }

  async request(
    url: string,
    init: RequestInit,
    scope?: PodRequestScope,
    retried = false,
  ): Promise<Response> {
    if (scope) {
      assertPodScopedUrl(url, scope.podRoot);
      const destination = new Headers(init.headers).get('Destination');
      if (destination) {
        assertPodScopedUrl(destination, scope.podRoot);
      }
    }

    const requestController = new AbortController();
    this.pendingRequests.add(requestController);
    const timeout = withTimeoutSignal(
      LINX_CONTRACT.podRequestTimeoutMs,
      init.signal,
      requestController.signal,
    );
    try {
      const token = await this.tokenProvider.getAccessToken(retried);
      const requestInit = {
        ...init,
        redirect: 'manual',
        signal: timeout.signal,
        headers: {
          ...init.headers,
          Authorization: `Bearer ${token}`,
        },
      };
      const response = await fetch(url, requestInit as RequestInit);

      if (response.status === 401 && !retried) {
        return this.request(url, init, scope, true);
      }
      if (response.status === 401) {
        await this.tokenProvider.expireSession();
      }
      if (
        (response.status >= 300 && response.status < 400) ||
        response.redirected ||
        (response.url && new URL(response.url).href !== new URL(url).href)
      ) {
        throw new LinxHTTPError(
          `Pod redirect was rejected (${response.status}).`,
          response.status,
          'Authenticated Pod requests must not follow redirects.',
        );
      }
      return response;
    } catch (error) {
      if (timeout.didTimeout()) {
        const timeoutError = new Error('Pod request timed out.');
        timeoutError.name = 'TimeoutError';
        throw timeoutError;
      }
      throw error;
    } finally {
      this.pendingRequests.delete(requestController);
      timeout.cleanup();
    }
  }
}
