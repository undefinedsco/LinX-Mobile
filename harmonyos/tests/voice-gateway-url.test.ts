import { describe, expect, test } from 'bun:test'
import { readFileSync } from 'node:fs'
import path from 'node:path'
import { readHeaderCaseInsensitive } from '../entry/src/main/ets/voice/VoiceHeaderLookup'

// Bun treats `.ets` as opaque files; transpile the exact ArkTS source directly as TS.
const gatewayUrlEtsPath = path.resolve(import.meta.dir, '../entry/src/main/ets/voice/VoiceGatewayUrl.ets')
const transpiled = new Bun.Transpiler({ loader: 'ts' }).transformSync(
  readFileSync(gatewayUrlEtsPath, 'utf8'),
)
const gatewayUrlMod = await import(
  `data:text/javascript;base64,${Buffer.from(transpiled, 'utf8').toString('base64')}`
) as {
  normalizeGatewayBaseUrl: (raw: string) => string
  extractGatewayOrigin: (normalizedBaseUrl: string) => string
  buildGatewayEndpoint: (normalizedBaseUrl: string, apiPath: string) => string
  resolveAudioExtension: (contentType: string, fallbackFormat: string) => string
}

const {
  normalizeGatewayBaseUrl,
  extractGatewayOrigin,
  buildGatewayEndpoint,
  resolveAudioExtension,
} = gatewayUrlMod

describe('VoiceGatewayUrl', () => {
  test('normalizes both bare host and trailing /v1/ without duplicating /v1', () => {
    const bare = normalizeGatewayBaseUrl('https://voice.example.com')
    const bareSlash = normalizeGatewayBaseUrl('https://voice.example.com///')
    const withV1 = normalizeGatewayBaseUrl('https://voice.example.com/v1')
    const withV1Slash = normalizeGatewayBaseUrl('https://voice.example.com/v1/')

    expect(bare).toBe('https://voice.example.com')
    expect(bareSlash).toBe('https://voice.example.com')
    expect(withV1).toBe('https://voice.example.com')
    expect(withV1Slash).toBe('https://voice.example.com')

    expect(buildGatewayEndpoint(withV1Slash, '/v1/audio/transcriptions')).toBe(
      'https://voice.example.com/v1/audio/transcriptions',
    )
    expect(buildGatewayEndpoint(bare, '/v1/audio/speech')).toBe(
      'https://voice.example.com/v1/audio/speech',
    )
  })

  test('strips only a trailing /v1 segment when a reverse-proxy prefix is present', () => {
    const normalized = normalizeGatewayBaseUrl('https://voice.example.com/openai/v1/')
    expect(normalized).toBe('https://voice.example.com/openai')
    expect(buildGatewayEndpoint(normalized, '/v1/audio/speech')).toBe(
      'https://voice.example.com/openai/v1/audio/speech',
    )

    // Must not truncate non-segment suffixes like /v1beta
    expect(normalizeGatewayBaseUrl('https://voice.example.com/v1beta')).toBe(
      'https://voice.example.com/v1beta',
    )
  })

  test('allows cleartext http only for loopback hosts', () => {
    expect(normalizeGatewayBaseUrl('http://localhost:3000/v1/')).toBe('http://localhost:3000')
    expect(normalizeGatewayBaseUrl('http://127.0.0.1:8080')).toBe('http://127.0.0.1:8080')
    expect(normalizeGatewayBaseUrl('http://[::1]:8080/v1')).toBe('http://[::1]:8080')
    expect(normalizeGatewayBaseUrl('http://voice.example.com')).toBe('')
    expect(normalizeGatewayBaseUrl('http://192.168.1.10:3000')).toBe('')
  })

  test('rejects userinfo, query, fragment, backslash, control chars, and invalid ports', () => {
    expect(normalizeGatewayBaseUrl('')).toBe('')
    expect(normalizeGatewayBaseUrl('ftp://voice.example.com')).toBe('')
    expect(normalizeGatewayBaseUrl('https://user:pass@voice.example.com')).toBe('')
    expect(normalizeGatewayBaseUrl('https://voice.example.com?token=secret')).toBe('')
    expect(normalizeGatewayBaseUrl('https://voice.example.com#frag')).toBe('')
    expect(normalizeGatewayBaseUrl('https://voice.example.com\\evil')).toBe('')
    expect(normalizeGatewayBaseUrl('https://voice.example.com\r\nX-Injected: 1')).toBe('')
    expect(normalizeGatewayBaseUrl('https://voice.example.com:99999')).toBe('')
    expect(normalizeGatewayBaseUrl('https://voice.example.com:abc')).toBe('')
  })

  test('extracts normalized origin for cross-origin token clearing checks', () => {
    expect(extractGatewayOrigin('https://Voice.Example.com/openai')).toBe('https://voice.example.com')
    expect(extractGatewayOrigin('https://voice.example.com:8443')).toBe('https://voice.example.com:8443')
  })

  test('resolves audio file extensions from Content-Type with fallback', () => {
    expect(resolveAudioExtension('audio/wav', 'mp3')).toBe('.wav')
    expect(resolveAudioExtension('audio/mpeg; charset=binary', 'wav')).toBe('.mp3')
    expect(resolveAudioExtension('application/octet-stream', 'flac')).toBe('.flac')
    expect(resolveAudioExtension('', '')).toBe('.mp3')
  })

  test('reads HTTP response headers case-insensitively without JSON serialization', () => {
    expect(readHeaderCaseInsensitive({ 'Content-Type': 'audio/wav' }, 'content-type')).toBe('audio/wav')
    expect(readHeaderCaseInsensitive({ 'content-type': 'audio/mpeg' }, 'Content-Type')).toBe('audio/mpeg')
    expect(readHeaderCaseInsensitive({ 'CONTENT-TYPE': ['audio/flac'] }, 'content-type')).toBe('audio/flac')
    expect(readHeaderCaseInsensitive({ 'X-Other': 'value' }, 'content-type')).toBe('')
    expect(readHeaderCaseInsensitive(null, 'content-type')).toBe('')
  })
})
