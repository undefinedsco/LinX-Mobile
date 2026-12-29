import { describe, expect, test } from 'bun:test'
import { readFileSync } from 'node:fs'
import path from 'node:path'

// Bun treats `.ets` as opaque files; transpile the exact ArkTS source directly as TS.
const hardeningEtsPath = path.resolve(import.meta.dir, '../entry/src/main/ets/voice/VoiceHardening.ets')
const transpiled = new Bun.Transpiler({ loader: 'ts' }).transformSync(
  readFileSync(hardeningEtsPath, 'utf8'),
)
const hardeningMod = await import(
  `data:text/javascript;base64,${Buffer.from(transpiled, 'utf8').toString('base64')}`
) as {
  MAX_GATEWAY_ERROR_DETAIL_LENGTH: number
  buildGatewayRequestHeaders: (
    authToken: string,
    contentType?: string,
    accept?: string,
  ) => { Accept?: string; 'Content-Type'?: string; Authorization?: string }
  redactSecrets: (input: string, secretToken?: string) => string
  formatGatewayHttpError: (
    prefix: string,
    statusCode: number,
    rawBody: string,
    secretToken?: string,
    maxLength?: number,
  ) => string
  resolveAudioFrameAction: (
    mode: 'idle' | 'phone_mic_vad' | 'earphone_continuous' | 'push_to_talk',
    desiredMode: 'idle' | 'phone_mic_vad' | 'earphone_continuous' | 'push_to_talk',
    pttActive: boolean,
    pttHeld: boolean,
  ) => 'drop' | 'ptt' | 'vad'
  shouldStopPushToTalkToIdle: (
    mode: 'idle' | 'phone_mic_vad' | 'earphone_continuous' | 'push_to_talk',
    desiredMode: 'idle' | 'phone_mic_vad' | 'earphone_continuous' | 'push_to_talk',
    wasHeld: boolean,
  ) => boolean
  TranscriptSequenceGuard: new () => {
    begin: () => number
    shouldApply: (seq: number) => boolean
    getLatestSeq: () => number
    getAppliedSeq: () => number
  }
}

const {
  MAX_GATEWAY_ERROR_DETAIL_LENGTH,
  buildGatewayRequestHeaders,
  redactSecrets,
  formatGatewayHttpError,
  resolveAudioFrameAction,
  shouldStopPushToTalkToIdle,
  TranscriptSequenceGuard,
} = hardeningMod

describe('buildGatewayRequestHeaders', () => {
  test('omits Content-Type for multipart uploads while preserving Accept and Authorization', () => {
    const headers = buildGatewayRequestHeaders('  token-abc  ', undefined, 'application/json')
    expect('Content-Type' in headers).toBe(false)
    expect(headers.Accept).toBe('application/json')
    expect(headers.Authorization).toBe('Bearer token-abc')
  })

  test('omits Content-Type when blank string is passed and omits Authorization when token is empty', () => {
    const headers = buildGatewayRequestHeaders('   ', '   ', 'application/json')
    expect('Content-Type' in headers).toBe(false)
    expect('Authorization' in headers).toBe(false)
    expect(headers.Accept).toBe('application/json')
  })

  test('sets Content-Type for JSON requests and preserves Authorization', () => {
    const headers = buildGatewayRequestHeaders('tok-123', 'application/json')
    expect(headers['Content-Type']).toBe('application/json')
    expect(headers.Authorization).toBe('Bearer tok-123')
    expect('Accept' in headers).toBe(false)
  })
})

describe('formatGatewayHttpError', () => {
  test('returns status-only error when response body is empty', () => {
    expect(formatGatewayHttpError('转写请求失败', 502, '')).toBe('转写请求失败 (HTTP 502)')
    expect(formatGatewayHttpError('转写请求失败', 502, '   \n\t ')).toBe('转写请求失败 (HTTP 502)')
  })

  test('extracts concise message from JSON error payloads', () => {
    expect(
      formatGatewayHttpError('转写请求失败', 400, JSON.stringify({ error: { message: 'Missing multipart boundary' } })),
    ).toBe('转写请求失败 (HTTP 400): Missing multipart boundary')

    expect(
      formatGatewayHttpError('语音合成请求失败', 422, JSON.stringify({ error: 'Unsupported voice' })),
    ).toBe('语音合成请求失败 (HTTP 422): Unsupported voice')

    expect(
      formatGatewayHttpError('转写请求失败', 401, JSON.stringify({ message: 'Unauthorized request' })),
    ).toBe('转写请求失败 (HTTP 401): Unauthorized request')

    expect(
      formatGatewayHttpError('转写请求失败', 400, JSON.stringify({ detail: 'Audio too short' })),
    ).toBe('转写请求失败 (HTTP 400): Audio too short')
  })

  test('collapses whitespace and truncates detail to max 160 characters', () => {
    const longText = `line1\n\t${'A'.repeat(240)}\r\nend`
    const formatted = formatGatewayHttpError('转写请求失败', 500, longText)
    const prefix = '转写请求失败 (HTTP 500): '
    expect(formatted.startsWith(prefix)).toBe(true)
    const detail = formatted.slice(prefix.length)
    expect(detail.length).toBeLessThanOrEqual(MAX_GATEWAY_ERROR_DETAIL_LENGTH)
    expect(detail.endsWith('...')).toBe(true)
    expect(detail.includes('\n')).toBe(false)
    expect(detail.includes('\t')).toBe(false)
  })

  test('never echoes active bearer token, xpod_inv_v1 tokens, or Authorization headers', () => {
    const secret = 'custom+secret.token/value==123'
    const invToken = 'xpod_inv_v1.payloadPart_123.sigPart-456'
    const apiKey = 'sk-proj1234567890abcdef'
    const body = JSON.stringify({
      error: {
        message: `Rejected ${secret}; also saw Bearer ${invToken} and ${apiKey}`,
      },
    })
    const formatted = formatGatewayHttpError('转写请求失败', 401, body, secret)
    expect(formatted.includes(secret)).toBe(false)
    expect(formatted.includes(invToken)).toBe(false)
    expect(formatted.includes('xpod_inv_v1.')).toBe(false)
    expect(formatted.includes(apiKey)).toBe(false)
    expect(formatted).toContain('[REDACTED]')

    const headerEcho = redactSecrets('Bad header Authorization: Bearer super_secret_xyz\nNext')
    expect(headerEcho.includes('super_secret_xyz')).toBe(false)
  })

  test('redacts before truncation so partial token prefixes cannot leak', () => {
    const invToken = 'xpod_inv_v1.very_long_secret_payload_that_crosses_the_truncation_boundary_0123456789'
    const body = `${'x'.repeat(145)} ${invToken}`
    const formatted = formatGatewayHttpError('转写请求失败', 401, body, invToken, 160)
    expect(formatted.includes('xpod_inv_v1')).toBe(false)
    expect(formatted.includes('very_long_secret')).toBe(false)
  })
})

describe('PTT sequencing & transition guards', () => {
  test('drops frames during async mode transition from phone_mic_vad to push_to_talk', () => {
    expect(resolveAudioFrameAction('phone_mic_vad', 'push_to_talk', false, true)).toBe('drop')
    expect(resolveAudioFrameAction('phone_mic_vad', 'push_to_talk', true, true)).toBe('drop')
    expect(resolveAudioFrameAction('phone_mic_vad', 'idle', false, false)).toBe('drop')
    expect(resolveAudioFrameAction('push_to_talk', 'idle', true, false)).toBe('drop')
  })

  test('routes frames accurately when steady-state mode matches desiredMode', () => {
    expect(resolveAudioFrameAction('idle', 'idle', false, false)).toBe('drop')
    expect(resolveAudioFrameAction('phone_mic_vad', 'phone_mic_vad', false, false)).toBe('vad')
    expect(resolveAudioFrameAction('earphone_continuous', 'earphone_continuous', false, false)).toBe('vad')
    expect(resolveAudioFrameAction('phone_mic_vad', 'phone_mic_vad', false, true)).toBe('drop')
    expect(resolveAudioFrameAction('push_to_talk', 'push_to_talk', false, false)).toBe('drop')
    expect(resolveAudioFrameAction('push_to_talk', 'push_to_talk', true, true)).toBe('ptt')
  })

  test('stops PTT capture back to idle when releasing from push_to_talk or pending PTT', () => {
    expect(shouldStopPushToTalkToIdle('push_to_talk', 'push_to_talk', true)).toBe(true)
    expect(shouldStopPushToTalkToIdle('push_to_talk', 'push_to_talk', false)).toBe(true)
    expect(shouldStopPushToTalkToIdle('phone_mic_vad', 'push_to_talk', false)).toBe(true)
    expect(shouldStopPushToTalkToIdle('phone_mic_vad', 'idle', true)).toBe(true)
    expect(shouldStopPushToTalkToIdle('phone_mic_vad', 'phone_mic_vad', false)).toBe(false)
    expect(shouldStopPushToTalkToIdle('idle', 'idle', false)).toBe(false)
  })
})

describe('TranscriptSequenceGuard', () => {
  test('applies in-order STT results and rejects slower stale responses', () => {
    const guard = new TranscriptSequenceGuard()
    const seq1 = guard.begin()
    const seq2 = guard.begin()
    expect(seq1).toBe(1)
    expect(seq2).toBe(2)
    expect(guard.getLatestSeq()).toBe(2)

    // Newer request finishes first.
    expect(guard.shouldApply(seq2)).toBe(true)
    expect(guard.getAppliedSeq()).toBe(2)

    // Older overlapping request finishes later and must be ignored.
    expect(guard.shouldApply(seq1)).toBe(false)
    expect(guard.getAppliedSeq()).toBe(2)

    // Subsequent newer request still applies cleanly.
    const seq3 = guard.begin()
    expect(guard.shouldApply(seq3)).toBe(true)
    expect(guard.getAppliedSeq()).toBe(3)
  })

  test('rejects duplicate replay of the same sequence number', () => {
    const guard = new TranscriptSequenceGuard()
    const seq1 = guard.begin()
    expect(guard.shouldApply(seq1)).toBe(true)
    expect(guard.shouldApply(seq1)).toBe(false)
  })
})
