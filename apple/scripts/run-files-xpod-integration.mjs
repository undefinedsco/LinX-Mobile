#!/usr/bin/env node

import { randomInt } from 'node:crypto'
import { existsSync } from 'node:fs'
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { spawn } from 'node:child_process'

const scriptDirectory = dirname(fileURLToPath(import.meta.url))
const appleRoot = resolve(scriptDirectory, '..')
const repositoryRoot = resolve(scriptDirectory, '../../../..')
const runtimeModuleURL = pathToFileURL(
  resolve(repositoryRoot, 'node_modules/@undefineds.co/xpod/dist/runtime/index.js'),
).href

const firstPort = 30_000
const portRange = 20_000
const portBlockSize = 10
const startupAttempts = 6
const integrationTest = 'LinXAppleTests/PodFilesXpodIntegrationTests'

function printUsage() {
  console.log(`Usage: node apple/scripts/run-files-xpod-integration.mjs [options]

Starts an isolated, authenticated xpod runtime and runs only the LinXApple
Files integration tests. No external account or committed secret is used.

Options:
  --simulator-id <uuid>       Exact simulator UUID
  --simulator-name <name>     Simulator name (default: iPhone 17 Pro)
  --project <path>            Xcode project path
                              (default: apple/LinXApple.xcodeproj)
  --scheme <name>             Scheme name (default: LinXApple)
  --xcodebuildmcp <path>      xcodebuildmcp executable (default: xcodebuildmcp)
  --probe-only                Validate xpod auth and LDP writes without XCTest
  --help                      Show this help

Example:
  node apple/scripts/run-files-xpod-integration.mjs \\
    --simulator-name 'iPhone 17 Pro'
`)
}

function parseArguments(argv) {
  const options = {
    project: resolve(appleRoot, 'LinXApple.xcodeproj'),
    scheme: 'LinXApple',
    simulatorId: undefined,
    simulatorName: undefined,
    xcodebuildmcp: 'xcodebuildmcp',
    probeOnly: false,
  }

  for (let index = 0; index < argv.length; index += 1) {
    const argument = argv[index]
    if (argument === '--help') {
      printUsage()
      process.exit(0)
    }
    if (argument === '--probe-only') {
      options.probeOnly = true
      continue
    }

    const value = argv[index + 1]
    if (!value || value.startsWith('--')) {
      throw new Error(`Missing value for ${argument}`)
    }
    index += 1

    switch (argument) {
      case '--simulator-id':
        options.simulatorId = value
        break
      case '--simulator-name':
        options.simulatorName = value
        break
      case '--project':
        options.project = resolve(process.cwd(), value)
        break
      case '--scheme':
        options.scheme = value
        break
      case '--xcodebuildmcp':
        options.xcodebuildmcp = value
        break
      default:
        throw new Error(`Unknown option: ${argument}`)
    }
  }

  if (options.simulatorId && options.simulatorName) {
    throw new Error('Choose either --simulator-id or --simulator-name, not both')
  }
  if (!options.simulatorId && !options.simulatorName) {
    options.simulatorName = 'iPhone 17 Pro'
  }

  return options
}

function pickPorts() {
  const slotCount = Math.floor(portRange / portBlockSize)
  const gatewayPort = firstPort + randomInt(slotCount) * portBlockSize
  return {
    gatewayPort,
    cssPort: gatewayPort + 1,
    apiPort: gatewayPort + 2,
    // Solid-OIDC permits plain HTTP only for localhost. Keep the services bound
    // to loopback while using the standards-compliant issuer/Pod hostname.
    baseURL: `http://localhost:${gatewayPort}/`,
  }
}

function isPortConflict(error) {
  if (!error || typeof error !== 'object') return false
  if (error.code === 'EADDRINUSE') return true
  if (typeof error.message === 'string' && error.message.includes('EADDRINUSE')) return true
  return isPortConflict(error.cause)
}

function closeConnectionHeaders(values = {}) {
  const headers = new Headers(values)
  headers.set('Connection', 'close')
  return headers
}

async function responseJSON(response, operation) {
  if (!response.ok) {
    const body = await response.text().catch(() => '')
    throw new Error(`${operation} failed with HTTP ${response.status}${body ? `: ${body}` : ''}`)
  }
  return response.json()
}

async function loginAccount(baseURL, email, password) {
  const response = await fetch(new URL('.account/login/password/', baseURL), {
    method: 'POST',
    headers: closeConnectionHeaders({
      Accept: 'application/json',
      'Content-Type': 'application/json',
    }),
    body: JSON.stringify({ email, password }),
  })
  const payload = await responseJSON(response, 'Seed account login')
  if (typeof payload.authorization !== 'string' || !payload.authorization) {
    throw new Error('Seed account login did not return a CSS account token')
  }
  return payload.authorization
}

async function accountPayload(baseURL, accountToken) {
  const response = await fetch(new URL('.account/', baseURL), {
    headers: closeConnectionHeaders({
      Accept: 'application/json',
      Authorization: `CSS-Account-Token ${accountToken}`,
    }),
  })
  return responseJSON(response, 'Account controls lookup')
}

function absoluteDirectoryURL(value, baseURL) {
  if (typeof value !== 'string' || !value.trim()) return null
  try {
    const url = new URL(value, baseURL).href
    return url.endsWith('/') ? url : `${url}/`
  } catch {
    return null
  }
}

function absoluteURL(value, baseURL) {
  if (typeof value !== 'string' || !value.trim()) return null
  try {
    return new URL(value, baseURL).href
  } catch {
    return null
  }
}

function linkedPod(payload, baseURL, podName) {
  const entries = Object.entries(payload.webIds ?? {}).flatMap(([webIDValue, podValue]) => {
    const webID = absoluteURL(webIDValue, baseURL)
    if (!webID) return []
    return [{
      webID,
      podURL: absoluteDirectoryURL(podValue, baseURL)
        ?? new URL(`${podName}/`, baseURL).href,
    }]
  })
  return entries.find(({ webID, podURL }) => {
    const webIDPod = new URL(webID).pathname.split('/').filter(Boolean)[0]
    const storagePod = new URL(podURL).pathname.split('/').filter(Boolean)[0]
    return webIDPod === podName || storagePod === podName
  }) ?? entries[0] ?? null
}

async function ensurePod({ baseURL, accountToken, payload, podName }) {
  const existing = linkedPod(payload, baseURL, podName)
  if (existing) return existing

  const endpoint = payload.controls?.account?.pod
  if (typeof endpoint !== 'string') {
    throw new Error('Seeded account did not expose a Pod creation control')
  }

  const response = await fetch(endpoint, {
    method: 'POST',
    headers: closeConnectionHeaders({
      Accept: 'application/json',
      Authorization: `CSS-Account-Token ${accountToken}`,
      'Content-Type': 'application/json',
    }),
    body: JSON.stringify({ name: podName }),
  })

  if (response.ok) {
    const created = await response.json().catch(() => ({}))
    const webID = absoluteURL(created.webId, baseURL)
    if (webID) {
      return {
        webID,
        podURL: absoluteDirectoryURL(created.pod, baseURL) ?? new URL(`${podName}/`, baseURL).href,
      }
    }
  } else {
    const text = await response.text().catch(() => '')
    const isExisting = response.status === 409
      || (response.status === 400 && /already registered to this account/i.test(text))
    if (!isExisting) {
      throw new Error(`Seed Pod creation failed with HTTP ${response.status}${text ? `: ${text}` : ''}`)
    }
  }

  const refreshed = await accountPayload(baseURL, accountToken)
  return linkedPod(refreshed, baseURL, podName) ?? {
    webID: new URL(`${podName}/profile/card#me`, baseURL).href,
    podURL: new URL(`${podName}/`, baseURL).href,
  }
}

async function createClientCredentials(payload, accountToken, webID) {
  const endpoint = payload.controls?.account?.clientCredentials
  if (typeof endpoint !== 'string') {
    throw new Error('Seeded account did not expose a client credentials control')
  }

  const response = await fetch(endpoint, {
    method: 'POST',
    headers: closeConnectionHeaders({
      Accept: 'application/json',
      Authorization: `CSS-Account-Token ${accountToken}`,
      'Content-Type': 'application/json',
    }),
    body: JSON.stringify({
      name: `linx-apple-files-${Date.now()}`,
      webId: webID,
    }),
  })
  const credentials = await responseJSON(response, 'Client credentials creation')
  if (typeof credentials.id !== 'string' || typeof credentials.secret !== 'string') {
    throw new Error('Client credentials response did not contain an id and secret')
  }
  return { id: credentials.id, secret: credentials.secret }
}

async function exchangeAccessToken(baseURL, credentials) {
  const discoveryResponse = await fetch(new URL('.well-known/openid-configuration', baseURL), {
    headers: closeConnectionHeaders({ Accept: 'application/json' }),
  })
  const discovery = await responseJSON(discoveryResponse, 'OIDC discovery')
  if (typeof discovery.token_endpoint !== 'string') {
    throw new Error('OIDC discovery did not return a token endpoint')
  }

  const body = new URLSearchParams({
    grant_type: 'client_credentials',
    scope: 'openid webid',
  })
  const tokenResponse = await fetch(discovery.token_endpoint, {
    method: 'POST',
    headers: closeConnectionHeaders({
      Accept: 'application/json',
      Authorization: `Basic ${Buffer.from(`${credentials.id}:${credentials.secret}`, 'utf8').toString('base64')}`,
      'Content-Type': 'application/x-www-form-urlencoded',
    }),
    body: body.toString(),
  })
  const tokenPayload = await responseJSON(tokenResponse, 'Client credentials exchange')
  if (typeof tokenPayload.access_token !== 'string' || !tokenPayload.access_token) {
    throw new Error('Client credentials exchange did not return an access token')
  }
  if (tokenPayload.token_type
    && String(tokenPayload.token_type).toLowerCase() !== 'bearer') {
    throw new Error(`xpod returned unsupported token type ${tokenPayload.token_type}`)
  }
  return {
    accessToken: tokenPayload.access_token,
    grantedScope: typeof tokenPayload.scope === 'string' ? tokenPayload.scope : null,
  }
}

function accessTokenClaims(accessToken) {
  const segments = accessToken.split('.')
  if (segments.length !== 3) return null
  try {
    const payload = JSON.parse(Buffer.from(segments[1], 'base64url').toString('utf8'))
    return {
      iss: payload.iss,
      sub: payload.sub,
      webid: payload.webid,
      aud: payload.aud,
      scope: payload.scope,
      client_id: payload.client_id,
      azp: payload.azp,
      cnf: payload.cnf && typeof payload.cnf === 'object'
        ? { jkt: typeof payload.cnf.jkt === 'string' ? '[present]' : undefined }
        : undefined,
    }
  } catch {
    return null
  }
}

async function podRequest(url, accessToken, init = {}) {
  const headers = closeConnectionHeaders(init.headers)
  headers.set('Authorization', `Bearer ${accessToken}`)
  return fetch(url, { ...init, headers })
}

async function responseDiagnostic(response) {
  const body = await response.text().catch(() => '')
  return {
    status: response.status,
    allow: response.headers.get('allow'),
    location: response.headers.get('location'),
    wwwAuthenticate: response.headers.get('www-authenticate'),
    body: body.slice(0, 500),
  }
}

async function verifyPodAuthorization({ podURL, deniedPodURL, accessToken }) {
  const suffix = `${Date.now()}-${randomInt(1_000_000)}`
  const fileURL = new URL(`auth-probe-${suffix}.txt`, podURL)
  const folderURL = new URL(`auth-probe-${suffix}/`, podURL)
  let createdFile = false
  let createdFolder = false

  try {
    const head = await podRequest(podURL, accessToken, { method: 'HEAD' })
    console.log(`xpod auth probe HEAD owner root: ${head.status}`)
    if (!head.ok) {
      throw new Error(`Owner HEAD probe failed: ${JSON.stringify(await responseDiagnostic(head))}`)
    }

    const put = await podRequest(fileURL, accessToken, {
      method: 'PUT',
      headers: {
        'Content-Type': 'text/plain',
        'If-None-Match': '*',
      },
      body: 'LinXApple authenticated write probe',
    })
    console.log(`xpod auth probe PUT owner resource: ${put.status}`)
    if (!put.ok) {
      throw new Error(`Owner PUT probe failed: ${JSON.stringify(await responseDiagnostic(put))}`)
    }
    createdFile = true

    const post = await podRequest(podURL, accessToken, {
      method: 'POST',
      headers: {
        'Content-Type': 'text/turtle',
        Link: '<http://www.w3.org/ns/ldp#BasicContainer>; rel="type"',
        Slug: `auth-probe-${suffix}`,
      },
      body: '',
    })
    console.log(`xpod auth probe POST owner LDP container: ${post.status}`)
    if (!post.ok) {
      throw new Error(`Owner LDP POST probe failed: ${JSON.stringify(await responseDiagnostic(post))}`)
    }
    createdFolder = true

    const denied = await podRequest(
      new URL(`auth-probe-${suffix}.txt`, deniedPodURL),
      accessToken,
      {
        method: 'PUT',
        headers: {
          'Content-Type': 'text/plain',
          'If-None-Match': '*',
        },
        body: 'This cross-Pod write must be forbidden',
      },
    )
    console.log(`xpod auth probe PUT denied Pod: ${denied.status}`)
    if (denied.status !== 403) {
      throw new Error(`Denied Pod probe expected 403: ${JSON.stringify(await responseDiagnostic(denied))}`)
    }
  } finally {
    if (createdFile) {
      const deletedFile = await podRequest(fileURL, accessToken, { method: 'DELETE' })
      console.log(`xpod auth probe DELETE owner resource: ${deletedFile.status}`)
      if (!deletedFile.ok) {
        throw new Error(
          `Owner DELETE probe failed: ${JSON.stringify(await responseDiagnostic(deletedFile))}`,
        )
      }
    }
    if (createdFolder) {
      const deletedFolder = await podRequest(folderURL, accessToken, { method: 'DELETE' })
      console.log(`xpod auth probe DELETE owner container: ${deletedFolder.status}`)
      if (!deletedFolder.ok) {
        throw new Error(
          `Owner container DELETE probe failed: ${JSON.stringify(await responseDiagnostic(deletedFolder))}`,
        )
      }
    }
  }
}

async function startRuntime(runtimeRoot, seedConfigPath) {
  const runtimeModule = await import(runtimeModuleURL)
  const startXpodRuntime = runtimeModule.startXpodRuntime
    ?? runtimeModule.default?.startXpodRuntime
  if (typeof startXpodRuntime !== 'function') {
    throw new Error('The installed xpod package does not export startXpodRuntime')
  }
  let lastError

  for (let attempt = 0; attempt < startupAttempts; attempt += 1) {
    const ports = pickPorts()
    try {
      const runtime = await startXpodRuntime({
        mode: 'local',
        transport: 'port',
        authMode: 'acp',
        runtimeRoot,
        baseUrl: ports.baseURL,
        bindHost: '127.0.0.1',
        gatewayPort: ports.gatewayPort,
        cssPort: ports.cssPort,
        apiPort: ports.apiPort,
        logLevel: process.env.XPOD_TEST_LOG_LEVEL || 'error',
        shorthand: { seedConfig: seedConfigPath },
      })
      return runtime
    } catch (error) {
      lastError = error
      if (!isPortConflict(error) || attempt === startupAttempts - 1) throw error
    }
  }

  throw lastError ?? new Error('Unable to start the local xpod runtime')
}

async function run(command, arguments_, options = {}) {
  return new Promise((resolvePromise, reject) => {
    const child = spawn(command, arguments_, {
      cwd: options.cwd ?? appleRoot,
      env: options.env ?? process.env,
      stdio: 'inherit',
    })
    child.once('error', reject)
    child.once('exit', (code, signal) => {
      if (code === 0) {
        resolvePromise()
      } else {
        reject(new Error(`${command} exited with ${signal ? `signal ${signal}` : `code ${code}`}`))
      }
    })
  })
}

async function runXCTest(options, runtimeRoot, environment) {
  if (!existsSync(options.project)) {
    throw new Error(`Xcode project not found: ${options.project}`)
  }

  const projectText = await readFile(
    join(options.project, 'project.pbxproj'),
    'utf8',
  )
  if (!projectText.includes('PodFilesXpodIntegrationTests.swift')) {
    throw new Error(
      'PodFilesXpodIntegrationTests.swift is not in the generated project. '
      + 'Regenerate LinXApple.xcodeproj from project.yml, then rerun this script.',
    )
  }

  const invocation = {
    projectPath: options.project,
    scheme: options.scheme,
    configuration: 'Debug',
    derivedDataPath: join(runtimeRoot, 'DerivedData'),
    testRunnerEnv: environment,
    onlyTesting: [integrationTest],
    // 2.6.x discovers selectors from extraArgs; keep this alongside the
    // structured onlyTesting field for compatibility across CLI versions.
    extraArgs: [
      `-only-testing:${integrationTest}`,
      '-disableAutomaticPackageResolution',
    ],
    progress: true,
    ...(options.simulatorId
      ? { simulatorId: options.simulatorId }
      : { simulatorName: options.simulatorName }),
  }

  await run(options.xcodebuildmcp, [
    'simulator',
    'test',
    '--json', JSON.stringify(invocation),
    '--output', 'text',
  ])
}

async function main() {
  const options = parseArguments(process.argv.slice(2))
  const nodeMajorVersion = Number.parseInt(process.versions.node.split('.')[0], 10)
  if (!Number.isFinite(nodeMajorVersion) || nodeMajorVersion < 22) {
    throw new Error(`Node.js 22 or newer is required by the local xpod runtime (found ${process.version}).`)
  }
  if (!existsSync(fileURLToPath(runtimeModuleURL))) {
    throw new Error('Local @undefineds.co/xpod runtime is missing. Run the repository install first.')
  }

  const runtimeRoot = await mkdtemp(join(tmpdir(), 'linx-apple-files-xpod-'))
  const seedConfigPath = join(runtimeRoot, 'seed-accounts.json')
  const owner = {
    email: 'linx-apple-files@example.test',
    password: 'LocalIntegrationOnly123!',
    podName: 'apple-files',
  }
  const deniedPodName = 'apple-files-denied'
  await writeFile(seedConfigPath, `${JSON.stringify([
    {
      email: owner.email,
      password: owner.password,
      pods: [{ name: owner.podName }],
    },
    {
      email: 'linx-apple-files-denied@example.test',
      password: 'LocalIntegrationOnly456!',
      pods: [{ name: deniedPodName }],
    },
  ], null, 2)}\n`, { mode: 0o600 })

  let runtime
  try {
    console.log('Starting isolated xpod runtime…')
    runtime = await startRuntime(runtimeRoot, seedConfigPath)

    const accountToken = await loginAccount(runtime.baseUrl, owner.email, owner.password)
    const payload = await accountPayload(runtime.baseUrl, accountToken)
    const pod = await ensurePod({
      baseURL: runtime.baseUrl,
      accountToken,
      payload,
      podName: owner.podName,
    })

    const deniedPodURL = new URL(`${deniedPodName}/`, runtime.baseUrl).href

    const credentials = await createClientCredentials(payload, accountToken, pod.webID)
    const { accessToken, grantedScope } = await exchangeAccessToken(runtime.baseUrl, credentials)
    const claims = accessTokenClaims(accessToken)
    console.log(`Issued Bearer claims: ${JSON.stringify({
      ...(claims ?? { format: 'opaque' }),
      grantedScope,
    })}`)
    await verifyPodAuthorization({
      podURL: pod.podURL,
      deniedPodURL,
      accessToken,
    })

    if (options.probeOnly) {
      console.log('LinXApple Files xpod authentication probes passed.')
      return
    }

    console.log(`Running ${integrationTest} against the isolated Pod…`)
    await runXCTest(options, runtimeRoot, {
      LINX_XPOD_INTEGRATION: '1',
      LINX_XPOD_ACCESS_TOKEN: accessToken,
      LINX_XPOD_POD_URL: pod.podURL,
      LINX_XPOD_DENIED_POD_URL: deniedPodURL,
    })
    console.log('LinXApple Files xpod integration passed.')
  } finally {
    if (runtime) await runtime.stop().catch(() => undefined)
    await rm(runtimeRoot, { recursive: true, force: true })
  }
}

main().catch((error) => {
  console.error(error instanceof Error ? error.message : String(error))
  process.exitCode = 1
})
