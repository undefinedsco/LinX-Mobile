#!/usr/bin/env node

import { randomInt } from 'node:crypto';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

function assert(condition, message) {
  if (!condition) {
    throw new Error(message);
  }
}

async function responseJSON(response, operation) {
  if (!response.ok) {
    const detail = await response.text().catch(() => '');
    throw new Error(
      `${operation} failed (${response.status})${detail ? `: ${detail}` : ''}`,
    );
  }
  return response.json();
}

function closeConnectionHeaders(values = {}) {
  const headers = new Headers(values);
  headers.set('Connection', 'close');
  return headers;
}

async function startRuntime(runtimeRoot, seedConfigPath) {
  const runtimeModule = await import('@undefineds.co/xpod/runtime');
  const startXpodRuntime =
    runtimeModule.startXpodRuntime ??
    runtimeModule.default?.startXpodRuntime;
  assert(
    typeof startXpodRuntime === 'function',
    'Installed xpod does not expose startXpodRuntime.',
  );

  let lastError;
  for (let attempt = 0; attempt < 6; attempt += 1) {
    const gatewayPort = 30_000 + randomInt(2_000) * 10;
    try {
      return await startXpodRuntime({
        mode: 'local',
        transport: 'port',
        authMode: 'acp',
        runtimeRoot,
        baseUrl: `http://localhost:${gatewayPort}/`,
        bindHost: '127.0.0.1',
        gatewayPort,
        cssPort: gatewayPort + 1,
        apiPort: gatewayPort + 2,
        logLevel: process.env.XPOD_TEST_LOG_LEVEL || 'error',
        shorthand: { seedConfig: seedConfigPath },
      });
    } catch (error) {
      lastError = error;
      const message = error instanceof Error ? error.message : String(error);
      if (!message.includes('EADDRINUSE')) {
        throw error;
      }
    }
  }
  throw lastError ?? new Error('Unable to start xpod.');
}

async function login(baseURL, email, password) {
  const response = await fetch(new URL('.account/login/password/', baseURL), {
    method: 'POST',
    headers: closeConnectionHeaders({
      Accept: 'application/json',
      'Content-Type': 'application/json',
    }),
    body: JSON.stringify({ email, password }),
  });
  const payload = await responseJSON(response, 'Account login');
  assert(
    typeof payload.authorization === 'string',
    'Account login did not return an authorization token.',
  );
  return payload.authorization;
}

async function accountPayload(baseURL, accountToken) {
  return responseJSON(
    await fetch(new URL('.account/', baseURL), {
      headers: closeConnectionHeaders({
        Accept: 'application/json',
        Authorization: `CSS-Account-Token ${accountToken}`,
      }),
    }),
    'Account controls lookup',
  );
}

function linkedPod(payload, baseURL, podName) {
  for (const [webID, pod] of Object.entries(payload.webIds ?? {})) {
    const podURL = new URL(
      typeof pod === 'string' ? pod : `${podName}/`,
      baseURL,
    ).href;
    if (
      new URL(webID, baseURL).pathname.includes(`/${podName}/`) ||
      new URL(podURL).pathname.includes(`/${podName}/`)
    ) {
      return {
        webID: new URL(webID, baseURL).href,
        podURL: podURL.endsWith('/') ? podURL : `${podURL}/`,
      };
    }
  }
  return null;
}

async function ensurePod(baseURL, accountToken, payload, podName) {
  const existing = linkedPod(payload, baseURL, podName);
  if (existing) {
    return existing;
  }

  const endpoint = payload.controls?.account?.pod;
  assert(typeof endpoint === 'string', 'Account did not expose Pod creation.');
  const response = await fetch(endpoint, {
    method: 'POST',
    headers: closeConnectionHeaders({
      Accept: 'application/json',
      Authorization: `CSS-Account-Token ${accountToken}`,
      'Content-Type': 'application/json',
    }),
    body: JSON.stringify({ name: podName }),
  });
  if (!response.ok && response.status !== 409) {
    const detail = await response.text().catch(() => '');
    throw new Error(
      `Pod creation failed (${response.status})${detail ? `: ${detail}` : ''}`,
    );
  }

  const refreshed = await accountPayload(baseURL, accountToken);
  return (
    linkedPod(refreshed, baseURL, podName) ?? {
      webID: new URL(`${podName}/profile/card#me`, baseURL).href,
      podURL: new URL(`${podName}/`, baseURL).href,
    }
  );
}

async function createCredentials(payload, accountToken, webID) {
  const endpoint = payload.controls?.account?.clientCredentials;
  assert(
    typeof endpoint === 'string',
    'Account did not expose client credentials.',
  );
  const credentials = await responseJSON(
    await fetch(endpoint, {
      method: 'POST',
      headers: closeConnectionHeaders({
        Accept: 'application/json',
        Authorization: `CSS-Account-Token ${accountToken}`,
        'Content-Type': 'application/json',
      }),
      body: JSON.stringify({
        name: `linx-mobile-files-${Date.now()}`,
        webId: webID,
      }),
    }),
    'Client credentials creation',
  );
  assert(
    typeof credentials.id === 'string' &&
      typeof credentials.secret === 'string',
    'Client credentials were incomplete.',
  );
  return credentials;
}

async function exchangeToken(baseURL, credentials) {
  const discovery = await responseJSON(
    await fetch(new URL('.well-known/openid-configuration', baseURL), {
      headers: closeConnectionHeaders({ Accept: 'application/json' }),
    }),
    'OIDC discovery',
  );
  const body = new URLSearchParams({
    grant_type: 'client_credentials',
    scope: 'openid webid',
  });
  const token = await responseJSON(
    await fetch(discovery.token_endpoint, {
      method: 'POST',
      headers: closeConnectionHeaders({
        Accept: 'application/json',
        Authorization: `Basic ${Buffer.from(
          `${credentials.id}:${credentials.secret}`,
        ).toString('base64')}`,
        'Content-Type': 'application/x-www-form-urlencoded',
      }),
      body: body.toString(),
    }),
    'Access token exchange',
  );
  assert(
    typeof token.access_token === 'string',
    'Token exchange did not return an access token.',
  );
  return token.access_token;
}

async function podFetch(url, token, init = {}) {
  const headers = closeConnectionHeaders(init.headers);
  headers.set('Authorization', `Bearer ${token}`);
  return fetch(url, { ...init, headers, redirect: 'manual' });
}

async function requireStatus(response, operation, expected) {
  if (
    expected
      ? !expected.includes(response.status)
      : response.status < 200 || response.status >= 300
  ) {
    const detail = await response.text().catch(() => '');
    throw new Error(
      `${operation} failed (${response.status})${detail ? `: ${detail}` : ''}`,
    );
  }
  return response;
}

async function createFolder(rootURL, folderName, token) {
  const folderURL = new URL(`${folderName}/`, rootURL);
  let response = await podFetch(folderURL, token, {
    method: 'MKCOL',
    headers: { 'If-None-Match': '*' },
  });
  if ([405, 501].includes(response.status)) {
    response = await podFetch(rootURL, token, {
      method: 'POST',
      headers: {
        'Content-Type': 'text/turtle',
        Link: '<http://www.w3.org/ns/ldp#BasicContainer>; rel="type"',
        Slug: folderName,
      },
      body: '',
    });
  }
  await requireStatus(response, 'Create folder');
  return folderURL;
}

async function copyOrMove(source, destination, token, method) {
  let response = await podFetch(source, token, {
    method,
    headers: { Destination: destination.href, Overwrite: 'F' },
  });
  if (![405, 501].includes(response.status)) {
    await requireStatus(response, method);
    return;
  }

  const sourceResponse = await requireStatus(
    await podFetch(source, token),
    `${method} fallback read`,
  );
  const body = await sourceResponse.arrayBuffer();
  response = await podFetch(destination, token, {
    method: 'PUT',
    headers: {
      'Content-Type':
        sourceResponse.headers.get('content-type') ??
        'application/octet-stream',
      'If-None-Match': '*',
    },
    body,
  });
  await requireStatus(response, `${method} fallback write`);
  if (method === 'MOVE') {
    const deleted = await podFetch(source, token, { method: 'DELETE' });
    if (!deleted.ok) {
      await podFetch(destination, token, { method: 'DELETE' });
      await requireStatus(deleted, 'MOVE fallback source delete');
    }
  }
}

async function verifyFilesContract({ podURL, deniedPodURL, token }) {
  const suffix = `${Date.now()}-${randomInt(1_000_000)}`;
  const folderURL = await createFolder(podURL, `mobile-files-${suffix}`, token);
  const textURL = new URL('note.txt', folderURL);
  const uploadURL = new URL('upload.bin', folderURL);
  const copiedURL = new URL('copied.txt', folderURL);
  const movedURL = new URL('moved.txt', folderURL);

  try {
    await requireStatus(
      await podFetch(textURL, token, {
        method: 'PUT',
        headers: {
          'Content-Type': 'text/plain',
          'If-None-Match': '*',
        },
        body: 'first',
      }),
      'Create text file',
    );
    await requireStatus(
      await podFetch(uploadURL, token, {
        method: 'PUT',
        headers: {
          'Content-Type': 'application/octet-stream',
          'If-None-Match': '*',
        },
        body: new Uint8Array([0, 1, 2, 3]),
      }),
      'Upload binary file',
    );

    const list = await requireStatus(
      await podFetch(new URL('-/sparql', folderURL), token, {
        method: 'POST',
        headers: {
          Accept: 'application/sparql-results+json',
          'Content-Type': 'application/sparql-query',
        },
        body: `SELECT ?resource WHERE { <${folderURL.href}> <http://www.w3.org/ns/ldp#contains> ?resource . }`,
      }),
      'List direct children',
    );
    const resources = (await list.json()).results?.bindings ?? [];
    assert(
      resources.some(binding => binding.resource?.value === textURL.href) &&
        resources.some(binding => binding.resource?.value === uploadURL.href),
      'SPARQL list did not return the created direct children.',
    );

    const head = await requireStatus(
      await podFetch(textURL, token, { method: 'HEAD' }),
      'Read metadata',
    );
    const etag = head.headers.get('etag');
    assert(etag, 'Metadata response did not include an ETag.');

    const staleWrite = await podFetch(textURL, token, {
      method: 'PUT',
      headers: {
        'Content-Type': 'text/plain',
        'If-Match': '"stale-etag"',
      },
      body: 'must-not-save',
    });
    assert(
      staleWrite.status === 412,
      `Stale ETag write expected 412, received ${staleWrite.status}.`,
    );
    await requireStatus(
      await podFetch(textURL, token, {
        method: 'PUT',
        headers: {
          'Content-Type': 'text/plain',
          'If-Match': etag,
        },
        body: 'updated',
      }),
      'Conditional text save',
    );
    const updated = await requireStatus(
      await podFetch(textURL, token),
      'Read updated text',
    );
    assert((await updated.text()) === 'updated', 'Saved text did not round-trip.');

    await copyOrMove(textURL, copiedURL, token, 'COPY');
    await copyOrMove(copiedURL, movedURL, token, 'MOVE');
    assert(
      (await podFetch(movedURL, token, { method: 'HEAD' })).ok,
      'Moved resource was not found.',
    );
    assert(
      (await podFetch(copiedURL, token, { method: 'HEAD' })).status === 404,
      'MOVE left the source resource behind.',
    );

    const denied = await podFetch(
      new URL(`mobile-files-${suffix}.txt`, deniedPodURL),
      token,
      {
        method: 'PUT',
        headers: {
          'Content-Type': 'text/plain',
          'If-None-Match': '*',
        },
        body: 'forbidden',
      },
    );
    assert(
      denied.status === 403,
      `Cross-Pod write expected 403, received ${denied.status}.`,
    );
  } finally {
    for (const resource of [movedURL, copiedURL, uploadURL, textURL]) {
      await podFetch(resource, token, { method: 'DELETE' }).catch(() => undefined);
    }
    await podFetch(folderURL, token, { method: 'DELETE' }).catch(() => undefined);
  }
}

async function main() {
  assert(
    Number.parseInt(process.versions.node.split('.')[0], 10) >= 22,
    'Node.js 22 or newer is required.',
  );

  const runtimeRoot = await mkdtemp(
    join(tmpdir(), 'linx-mobile-files-xpod-'),
  );
  const previousWorkingDirectory = process.cwd();
  process.chdir(runtimeRoot);
  const seedPath = join(runtimeRoot, 'seed-accounts.json');
  const owner = {
    email: 'linx-mobile-files@example.test',
    password: 'LocalIntegrationOnly123!',
    podName: 'mobile-files',
  };
  const deniedPodName = 'mobile-files-denied';
  await writeFile(
    seedPath,
    `${JSON.stringify(
      [
        {
          email: owner.email,
          password: owner.password,
          pods: [{ name: owner.podName }],
        },
        {
          email: 'linx-mobile-files-denied@example.test',
          password: 'LocalIntegrationOnly456!',
          pods: [{ name: deniedPodName }],
        },
      ],
      null,
      2,
    )}\n`,
    { mode: 0o600 },
  );

  let runtime;
  try {
    runtime = await startRuntime(runtimeRoot, seedPath);
    const accountToken = await login(
      runtime.baseUrl,
      owner.email,
      owner.password,
    );
    const payload = await accountPayload(runtime.baseUrl, accountToken);
    const pod = await ensurePod(
      runtime.baseUrl,
      accountToken,
      payload,
      owner.podName,
    );
    const credentials = await createCredentials(
      payload,
      accountToken,
      pod.webID,
    );
    const token = await exchangeToken(runtime.baseUrl, credentials);
    await verifyFilesContract({
      podURL: new URL(pod.podURL),
      deniedPodURL: new URL(`${deniedPodName}/`, runtime.baseUrl),
      token,
    });
    console.log('LinXMobile Files xpod integration passed.');
  } finally {
    await runtime?.stop().catch(() => undefined);
    process.chdir(previousWorkingDirectory);
    await rm(runtimeRoot, { recursive: true, force: true });
  }
}

main().catch(error => {
  console.error(error instanceof Error ? error.message : String(error));
  process.exitCode = 1;
});
