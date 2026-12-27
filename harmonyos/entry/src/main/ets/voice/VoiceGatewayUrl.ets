/**
 * Pure ArkTS / TypeScript helpers for OpenAI-compatible voice gateway URLs
 * and audio content-type resolution.
 *
 * Intentionally has ZERO HarmonyOS SDK imports so it compiles identically under
 * HarmonyOS NEXT ArkTS strict mode and executes cleanly in `bun test`.
 */

const LOOPBACK_HOSTS: string[] = ['localhost', '127.0.0.1', '::1']

function hasControlOrWhitespace(value: string): boolean {
  for (let i = 0; i < value.length; i++) {
    const code = value.charCodeAt(i)
    if (code <= 0x20 || code === 0x7f) {
      return true
    }
  }
  return false
}

function isLoopbackHost(hostname: string): boolean {
  const lower = hostname.toLowerCase()
  for (let i = 0; i < LOOPBACK_HOSTS.length; i++) {
    if (lower === LOOPBACK_HOSTS[i]) {
      return true
    }
  }
  return false
}

interface ParsedAuthority {
  hostname: string
  valid: boolean
}

function parseAuthority(authority: string): ParsedAuthority {
  if (!authority || authority.includes('@') || authority.includes('\\')) {
    return { hostname: '', valid: false }
  }

  // IPv6 literal authority: [::1] or [::1]:3000
  if (authority.startsWith('[')) {
    const closeIdx = authority.indexOf(']')
    if (closeIdx <= 1) {
      return { hostname: '', valid: false }
    }
    const ipv6Host = authority.slice(1, closeIdx)
    const rest = authority.slice(closeIdx + 1)
    if (rest.length > 0) {
      if (!rest.startsWith(':')) {
        return { hostname: '', valid: false }
      }
      const portStr = rest.slice(1)
      if (!/^\d+$/.test(portStr)) {
        return { hostname: '', valid: false }
      }
      const port = Number.parseInt(portStr, 10)
      if (port < 1 || port > 65535) {
        return { hostname: '', valid: false }
      }
    }
    return { hostname: ipv6Host, valid: true }
  }

  const colonIdx = authority.lastIndexOf(':')
  let host = authority
  if (colonIdx !== -1) {
    if (authority.indexOf(':') !== colonIdx) {
      return { hostname: '', valid: false }
    }
    host = authority.slice(0, colonIdx)
    const portStr = authority.slice(colonIdx + 1)
    if (!/^\d+$/.test(portStr)) {
      return { hostname: '', valid: false }
    }
    const port = Number.parseInt(portStr, 10)
    if (port < 1 || port > 65535) {
      return { hostname: '', valid: false }
    }
  }

  if (!host || host.includes(' ')) {
    return { hostname: '', valid: false }
  }
  return { hostname: host, valid: true }
}

function stripTrailingSlashes(value: string): string {
  let end = value.length
  while (end > 0 && value.charAt(end - 1) === '/') {
    end -= 1
  }
  return value.slice(0, end)
}

/**
 * Normalizes and validates an OpenAI-compatible voice gateway base URL.
 *
 * - Requires `https://` for non-loopback hosts (`http://` allowed only for
 *   `localhost`, `127.0.0.1`, and `[::1]`).
 * - Rejects userinfo, query strings, fragments, backslashes, whitespace, and
 *   ASCII control characters.
 * - Strips trailing slashes and a single trailing `/v1` segment so callers can
 *   safely append `/v1/audio/transcriptions` or `/v1/audio/speech` without
 *   duplicating `/v1`.
 */
export function normalizeGatewayBaseUrl(raw: string): string {
  if (typeof raw !== 'string') {
    return ''
  }
  const trimmed = raw.trim()
  if (!trimmed || hasControlOrWhitespace(trimmed) || trimmed.includes('\\')) {
    return ''
  }

  const match = trimmed.match(/^(https?):\/\/([^/?#]+)(\/[^?#]*)?$/i)
  if (!match) {
    return ''
  }

  const scheme = match[1].toLowerCase()
  const authority = match[2]
  const rawPath = match[3] ? match[3] : ''

  const parsedAuthority = parseAuthority(authority)
  if (!parsedAuthority.valid) {
    return ''
  }

  if (scheme === 'http' && !isLoopbackHost(parsedAuthority.hostname)) {
    return ''
  }

  let cleanPath = stripTrailingSlashes(rawPath)
  if (cleanPath === '/v1') {
    cleanPath = ''
  } else if (cleanPath.endsWith('/v1')) {
    cleanPath = stripTrailingSlashes(cleanPath.slice(0, cleanPath.length - 3))
  }

  return `${scheme}://${authority}${cleanPath}`
}

export function extractGatewayOrigin(normalizedBaseUrl: string): string {
  const match = normalizedBaseUrl.match(/^(https?):\/\/([^/?#]+)/i)
  if (!match) {
    return ''
  }
  return `${match[1].toLowerCase()}://${match[2].toLowerCase()}`
}

export function buildGatewayEndpoint(normalizedBaseUrl: string, apiPath: string): string {
  const cleanBase = stripTrailingSlashes(normalizedBaseUrl)
  const cleanPath = apiPath.startsWith('/') ? apiPath : `/${apiPath}`
  return `${cleanBase}${cleanPath}`
}

export function resolveAudioExtension(contentType: string, fallbackFormat: string): string {
  const lower = contentType.toLowerCase()
  if (lower.includes('wav')) {
    return '.wav'
  }
  if (lower.includes('mpeg') || lower.includes('mp3')) {
    return '.mp3'
  }
  if (lower.includes('aac') || lower.includes('mp4')) {
    return '.m4a'
  }
  if (lower.includes('ogg') || lower.includes('opus')) {
    return '.ogg'
  }
  if (lower.includes('flac')) {
    return '.flac'
  }
  const cleanFallback = fallbackFormat.trim().toLowerCase()
  if (cleanFallback === 'wav' || cleanFallback === 'mp3' || cleanFallback === 'aac' || cleanFallback === 'flac') {
    return `.${cleanFallback}`
  }
  return '.mp3'
}
