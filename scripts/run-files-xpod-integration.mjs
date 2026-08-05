#!/usr/bin/env node

import { randomInt } from 'node:crypto';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  approveFilesProposal,
  createFilesAccessProposal,
  createFilesProposalBase,
  createFilesSceneTarget,
  filesFavoriteResourceUri,
  filesWorkflowResourceUris,
  parseFilesApprovalTurtle,
  parseFilesAuditTurtle,
  parseFilesFavoriteTurtle,
  parseFilesInboxTurtle,
  parseFilesProposalTurtle,
  rejectFilesProposal,
  renderFilesFavoriteTurtle,
  stageFilesProposalWorkflow,
} from '@undefineds.co/models/files';
import {
  filesXpodTestEnvironment,
  loadXpodTestRuntime,
} from './load-xpod-test-runtime.mjs';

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
  const runtimeModule = await loadXpodTestRuntime();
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
        env: filesXpodTestEnvironment('linx-mobile-files'),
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

class XpodWorkflowTransport {
  constructor(label, podURL, token) {
    this.label = label;
    this.podURL = podURL;
    this.token = token;
  }

  async readResource(uri, signal) {
    const response = await podFetch(new URL(uri), this.token, { signal });
    return {
      status: response.status,
      content: await response.text(),
      contentType: response.headers.get('content-type'),
      etag: response.headers.get('etag'),
    };
  }

  async writeResource(input) {
    const headers = { 'Content-Type': input.contentType };
    if (input.ifMatch) headers['If-Match'] = input.ifMatch;
    if (input.ifNoneMatch) headers['If-None-Match'] = '*';
    const response = await podFetch(new URL(input.uri), this.token, {
      method: input.method,
      headers,
      body: input.content,
      signal: input.signal,
    });
    return {
      status: response.status,
      content: await response.text(),
      etag: response.headers.get('etag'),
    };
  }

  async ensureParentContainers(uri, signal) {
    const resource = new URL(uri);
    assert(
      resource.origin === this.podURL.origin &&
        resource.pathname.startsWith(this.podURL.pathname),
      `${this.label} attempted to create a workflow container outside the selected Pod.`,
    );
    const relative = resource.pathname.slice(this.podURL.pathname.length);
    const parentSegments = relative.split('/').filter(Boolean).slice(0, -1);
    let current = new URL(this.podURL);
    for (const segment of parentSegments) {
      current = new URL(`${segment}/`, current);
      const existing = await podFetch(current, this.token, {
        method: 'HEAD',
        signal,
      });
      if (existing.ok) continue;
      if (existing.status !== 404 && existing.status !== 410) {
        await requireStatus(existing, `${this.label} inspect workflow container`);
      }
      const created = await podFetch(current, this.token, {
        method: 'MKCOL',
        headers: { 'If-None-Match': '*' },
        signal,
      });
      await requireStatus(
        created,
        `${this.label} create workflow container`,
        [200, 201, 204, 205, 405, 412],
      );
    }
  }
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

function aiContentProposal({
  podURL,
  targetURL,
  baseEtag,
  sequence,
  createdAt,
  proposedContent,
}) {
  const base = createFilesProposalBase({
    podRootUri: podURL.href,
    category: 'ai',
    label: `cross-client-${sequence}`,
    createdAt,
    sequence,
    baseEtag,
    identityParts: [targetURL.href, proposedContent],
  });
  return {
    ...base,
    kind: 'ai-change-proposal',
    operation: 'replace-content',
    targetResourceUri: targetURL.href,
    documentUri: null,
    subject: null,
    agentWebId: null,
    summary: `Cross-client change ${sequence}`,
    diff: `- previous\n+ ${proposedContent}`,
    reason: 'Cross-client Files acceptance',
    proposedContent,
  };
}

async function verifyCrossClientWorkflow({podURL, token, actorWebId}) {
  const suffix = `${Date.now()}-${randomInt(1_000_000)}`;
  const folderURL = await createFolder(
    podURL,
    `cross-client-files-${suffix}`,
    token,
  );
  const targetURL = new URL('canonical.txt', folderURL);
  const wacURL = new URL('canonical.txt.acl', folderURL);
  const rn = new XpodWorkflowTransport('RN', podURL, token);
  const apple = new XpodWorkflowTransport('Apple', podURL, token);
  const web = new XpodWorkflowTransport('Web', podURL, token);

  try {
    await requireStatus(
      await podFetch(targetURL, token, {
        method: 'PUT',
        headers: {
          'Content-Type': 'text/plain',
          'If-None-Match': '*',
        },
        body: 'original',
      }),
      'Seed cross-client canonical Resource',
    );
    const initial = await rn.readResource(targetURL.href);
    assert(initial.etag, 'RN did not observe the canonical ETag.');
    const approvedAt = new Date().toISOString();
    const proposal = aiContentProposal({
      podURL,
      targetURL,
      baseEtag: initial.etag,
      sequence: 1,
      createdAt: approvedAt,
      proposedContent: 'approved across clients',
    });

    await stageFilesProposalWorkflow({
      proposal,
      podRootUri: podURL.href,
      transport: rn,
    });
    const appleProposalResource = await apple.readResource(
      proposal.proposalResourceUri,
    );
    const appleProposal = parseFilesProposalTurtle(
      appleProposalResource.content,
      proposal.proposalResourceUri,
    );
    assert(
      appleProposal?.idempotencyKey === proposal.idempotencyKey,
      `Apple did not observe the RN proposal through the shared contract: ${JSON.stringify({
        status: appleProposalResource.status,
        contentType: appleProposalResource.contentType,
        parsedKind: appleProposal?.kind ?? null,
      })}`,
    );
    const pendingResources = filesWorkflowResourceUris({
      podRootUri: podURL.href,
      proposalId: proposal.id,
    });
    const pendingApproval = await apple.readResource(
      pendingResources.approvalResourceUri,
    );
    assert(
      parseFilesApprovalTurtle(
        pendingApproval.content,
        pendingResources.approvalResourceUri,
      )?.status === 'pending',
      'Apple did not observe the pending Approval.',
    );

    const applied = await approveFilesProposal({
      proposal: appleProposal,
      podRootUri: podURL.href,
      actorWebId,
      transport: apple,
      decidedAt: approvedAt,
    });
    assert(applied.status === 'applied', 'Apple did not apply the RN proposal.');

    const approvedResources = filesWorkflowResourceUris({
      podRootUri: podURL.href,
      proposalId: proposal.id,
      decidedAt: approvedAt,
    });
    const [canonical, immutableProposal, approval, audit, inbox, notification] =
      await Promise.all([
        web.readResource(targetURL.href),
        web.readResource(proposal.proposalResourceUri),
        web.readResource(approvedResources.approvalResourceUri),
        web.readResource(approvedResources.auditResourceUri),
        web.readResource(approvedResources.inboxResourceUri),
        web.readResource(approvedResources.notificationResourceUri),
      ]);
    assert(
      canonical.content === 'approved across clients',
      'Web did not observe approved canonical content.',
    );
    assert(
      parseFilesProposalTurtle(
        immutableProposal.content,
        proposal.proposalResourceUri,
      )?.id === proposal.id,
      'The immutable Proposal changed or disappeared after approval.',
    );
    assert(
      parseFilesApprovalTurtle(
        approval.content,
        approvedResources.approvalResourceUri,
      )?.status === 'approved',
      'RN/Web did not observe the approved Approval.',
    );
    assert(
      parseFilesAuditTurtle(
        audit.content,
        approvedResources.auditResourceUri,
      )?.decision === 'approved',
      'RN/Web did not observe the approval Audit.',
    );
    assert(
      parseFilesInboxTurtle(
        inbox.content,
        approvedResources.inboxResourceUri,
      )?.proposalId === proposal.id &&
        parseFilesInboxTurtle(
          notification.content,
          approvedResources.notificationResourceUri,
        )?.proposalId === proposal.id,
      'RN/Web did not observe consistent Inbox and Notification records.',
    );

    const favoriteResourceUri = filesFavoriteResourceUri(
      podURL.href,
      targetURL.href,
    );
    const favorite = {
      contractVersion: 1,
      id: `${favoriteResourceUri}#favorite`,
      targetUri: targetURL.href,
      title: 'Cross-client canonical',
      scene: createFilesSceneTarget({
        resourceUri: targetURL.href,
        containerUri: folderURL.href,
      }),
      createdAt: approvedAt,
    };
    await rn.ensureParentContainers(favoriteResourceUri);
    const favoriteWrite = await rn.writeResource({
      uri: favoriteResourceUri,
      method: 'PUT',
      content: renderFilesFavoriteTurtle(favorite),
      contentType: 'text/turtle',
      ifNoneMatch: true,
    });
    assert(
      favoriteWrite.status >= 200 && favoriteWrite.status < 300,
      'RN could not persist the shared Favorite.',
    );
    const appleFavoriteResource = await apple.readResource(favoriteResourceUri);
    assert(
      parseFilesFavoriteTurtle(
        appleFavoriteResource.content,
        favoriteResourceUri,
      )?.scene.resourceUri === targetURL.href,
      'Apple did not restore the RN Favorite scene by canonical URI.',
    );

    const wacAt = new Date(Date.now() + 500).toISOString();
    const wacBeforeApply = await web.readResource(wacURL.href);
    const wacProposal = createFilesAccessProposal({
      podRootUri: podURL.href,
      label: 'cross-client-wac-apply',
      sequence: 2,
      createdAt: wacAt,
      baseEtag: wacBeforeApply.etag,
      ownerUri: targetURL.href,
      activePolicyUri: wacURL.href,
      targetPolicyUri: wacURL.href,
      provider: 'acl',
      audience: 'agent',
      audienceRef: actorWebId,
      role: 'editor',
      modes: ['read', 'append', 'write'],
      reason: 'Cross-client confirmed WAC policy application',
    });
    await stageFilesProposalWorkflow({
      proposal: wacProposal,
      podRootUri: podURL.href,
      transport: rn,
    });
    const wacApplied = await approveFilesProposal({
      proposal: wacProposal,
      podRootUri: podURL.href,
      actorWebId,
      transport: apple,
      decidedAt: wacAt,
    });
    assert(
      wacApplied.status === 'applied' &&
        wacApplied.operations[0]?.state === 'applied',
      'Apple did not apply the confirmed linked WAC policy.',
    );
    const wacResources = filesWorkflowResourceUris({
      podRootUri: podURL.href,
      proposalId: wacProposal.id,
      decidedAt: wacAt,
    });
    const [wacAfterApply, wacApproval, wacAudit, canonicalAfterWac] =
      await Promise.all([
        web.readResource(wacURL.href),
        web.readResource(wacResources.approvalResourceUri),
        web.readResource(wacResources.auditResourceUri),
        web.readResource(targetURL.href),
      ]);
    assert(
      wacAfterApply.status >= 200 &&
        wacAfterApply.status < 300 &&
        wacAfterApply.content.includes(actorWebId),
      'Web did not observe the applied WAC authorization.',
    );
    assert(
      canonicalAfterWac.content === 'approved across clients',
      'WAC application modified the owner Resource content.',
    );
    assert(
      parseFilesApprovalTurtle(
        wacApproval.content,
        wacResources.approvalResourceUri,
      )?.status === 'approved' &&
        parseFilesAuditTurtle(
          wacAudit.content,
          wacResources.auditResourceUri,
        )?.decision === 'approved',
      'Clients did not observe the WAC Approval and Audit.',
    );

    const beforeReject = await rn.readResource(targetURL.href);
    const rejectedAt = new Date(Date.now() + 1_000).toISOString();
    const rejectedProposal = aiContentProposal({
      podURL,
      targetURL,
      baseEtag: beforeReject.etag,
      sequence: 2,
      createdAt: rejectedAt,
      proposedContent: 'must never become canonical',
    });
    await stageFilesProposalWorkflow({
      proposal: rejectedProposal,
      podRootUri: podURL.href,
      transport: rn,
    });
    await rejectFilesProposal({
      proposal: rejectedProposal,
      podRootUri: podURL.href,
      actorWebId,
      transport: apple,
      decidedAt: rejectedAt,
    });
    const rejectedResources = filesWorkflowResourceUris({
      podRootUri: podURL.href,
      proposalId: rejectedProposal.id,
      decidedAt: rejectedAt,
    });
    const [afterReject, rejectedApproval, rejectedAudit] = await Promise.all([
      web.readResource(targetURL.href),
      web.readResource(rejectedResources.approvalResourceUri),
      web.readResource(rejectedResources.auditResourceUri),
    ]);
    assert(
      afterReject.content === 'approved across clients',
      'Reject modified the canonical Resource.',
    );
    assert(
      parseFilesApprovalTurtle(
        rejectedApproval.content,
        rejectedResources.approvalResourceUri,
      )?.status === 'rejected' &&
        parseFilesAuditTurtle(
          rejectedAudit.content,
          rejectedResources.auditResourceUri,
        )?.decision === 'rejected',
      'Clients did not observe the rejected Approval and Audit.',
    );

    const reviewedAt = new Date(Date.now() + 2_000).toISOString();
    const acrURL = new URL('canonical.txt.acr', folderURL);
    const acrBeforeReview = await web.readResource(acrURL.href);
    const acrProposal = createFilesAccessProposal({
      podRootUri: podURL.href,
      label: 'cross-client-acr-review',
      sequence: 3,
      createdAt: reviewedAt,
      baseEtag: acrBeforeReview.etag,
      ownerUri: targetURL.href,
      activePolicyUri: acrURL.href,
      targetPolicyUri: acrURL.href,
      provider: 'acr',
      audience: 'agent',
      audienceRef: actorWebId,
      role: 'editor',
      modes: ['read', 'append', 'write'],
      reason: 'Cross-client ACP review without canonical write',
    });
    await stageFilesProposalWorkflow({
      proposal: acrProposal,
      podRootUri: podURL.href,
      transport: rn,
    });
    const reviewed = await approveFilesProposal({
      proposal: acrProposal,
      podRootUri: podURL.href,
      actorWebId,
      transport: apple,
      decidedAt: reviewedAt,
    });
    assert(
      reviewed.status === 'reviewed' &&
        reviewed.operations[0]?.state === 'reviewed-no-write',
      'Apple did not preserve ACR approval as a review-only operation.',
    );
    const reviewResources = filesWorkflowResourceUris({
      podRootUri: podURL.href,
      proposalId: acrProposal.id,
      decidedAt: reviewedAt,
    });
    const [acrAfterReview, reviewedApproval, reviewedAudit] = await Promise.all([
      web.readResource(acrURL.href),
      web.readResource(reviewResources.approvalResourceUri),
      web.readResource(reviewResources.auditResourceUri),
    ]);
    assert(
      acrAfterReview.status === acrBeforeReview.status &&
        acrAfterReview.content === acrBeforeReview.content &&
        acrAfterReview.etag === acrBeforeReview.etag,
      'ACR review modified the canonical access policy.',
    );
    assert(
      parseFilesApprovalTurtle(
        reviewedApproval.content,
        reviewResources.approvalResourceUri,
      )?.status === 'approved' &&
        parseFilesAuditTurtle(
          reviewedAudit.content,
          reviewResources.auditResourceUri,
        )?.decision === 'approved',
      'Clients did not observe the review-only Approval and Audit.',
    );
  } finally {
    await podFetch(wacURL, token, { method: 'DELETE' }).catch(() => undefined);
    await podFetch(targetURL, token, { method: 'DELETE' }).catch(() => undefined);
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
    await verifyCrossClientWorkflow({
      podURL: new URL(pod.podURL),
      token,
      actorWebId: pod.webID,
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
