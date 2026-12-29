import { VoiceCaptureMode } from './VoiceTypes'

/**
 * Pure ArkTS / TypeScript helpers for HarmonyOS NEXT voice gateway requests,
 * secret-free HTTP error formatting, PTT state transitions, and monotonic STT
 * response ordering.
 *
 * Intentionally has ZERO HarmonyOS SDK imports so it compiles identically under
 * HarmonyOS NEXT ArkTS strict mode and executes cleanly in `bun test`.
 */

export const MAX_GATEWAY_ERROR_DETAIL_LENGTH: number = 160

export interface GatewayRequestHeaders {
  Accept?: string
  'Content-Type'?: string
  Authorization?: string
}

interface GatewayErrorInner {
  message?: string
}

interface GatewayErrorPayload {
  error?: GatewayErrorInner | string
  message?: string
  detail?: string
}

export type AudioFrameAction = 'drop' | 'ptt' | 'vad'

/**
 * Builds request headers for `@kit.NetworkKit` HTTP calls.
 *
 * When `contentType` is omitted or blank (for `multiFormDataList` uploads),
 * `'Content-Type'` is intentionally NOT set so `@kit.NetworkKit` emits the
 * proper `multipart/form-data; boundary=...` header expected by `formData()`.
 */
export function buildGatewayRequestHeaders(
  authToken: string,
  contentType?: string,
  accept?: string,
): GatewayRequestHeaders {
  const cleanContentType = typeof contentType === 'string' ? contentType.trim() : ''
  const cleanAccept = typeof accept === 'string' ? accept.trim() : ''
  const cleanToken = typeof authToken === 'string' ? authToken.trim() : ''

  let headers: GatewayRequestHeaders
  if (cleanContentType.length > 0) {
    headers = {
      'Content-Type': cleanContentType,
    }
  } else {
    headers = {}
  }

  if (cleanAccept.length > 0) {
    headers.Accept = cleanAccept
  }
  if (cleanToken.length > 0) {
    headers.Authorization = `Bearer ${cleanToken}`
  }
  return headers
}

/**
 * Replaces known token patterns and the active bearer secret before any HTTP
 * error text can reach UI state, logs, or WebView events.
 */
export function redactSecrets(input: string, secretToken?: string): string {
  let out = input
  const cleanSecret = typeof secretToken === 'string' ? secretToken.trim() : ''
  if (cleanSecret.length > 0) {
    out = out.split(cleanSecret).join('[REDACTED]')
  }
  out = out.replace(/Authorization\s*:\s*[^\r\n,;]+/gi, 'Authorization: [REDACTED]')
  out = out.replace(/Bearer\s+\S+/gi, 'Bearer [REDACTED]')
  out = out.replace(/xpod_inv_v1\.[A-Za-z0-9._-]+/gi, '[REDACTED]')
  out = out.replace(/\bsk-[A-Za-z0-9_-]{8,}/g, '[REDACTED]')
  return out
}

function collapseWhitespace(input: string): string {
  return input.replace(/[\x00-\x1f\x7f]+/g, ' ').replace(/\s+/g, ' ').trim()
}

function extractRawErrorDetail(rawBody: string): string {
  const trimmed = rawBody.trim()
  if (!trimmed) {
    return ''
  }
  if (trimmed.startsWith('{')) {
    try {
      const parsed = JSON.parse(trimmed) as GatewayErrorPayload
      if (parsed) {
        if (typeof parsed.error === 'string' && parsed.error.trim().length > 0) {
          return parsed.error
        }
        if (parsed.error && typeof parsed.error === 'object') {
          const inner = parsed.error as GatewayErrorInner
          if (typeof inner.message === 'string' && inner.message.trim().length > 0) {
            return inner.message
          }
        }
        if (typeof parsed.message === 'string' && parsed.message.trim().length > 0) {
          return parsed.message
        }
        if (typeof parsed.detail === 'string' && parsed.detail.trim().length > 0) {
          return parsed.detail
        }
      }
    } catch {
      // Fall back to sanitized plain-text body.
    }
  }
  return trimmed
}

/**
 * Formats a non-2xx STT/TTS HTTP error with a secret-free, truncated detail
 * extracted from the response body.
 *
 * Redaction always runs before truncation so partial token prefixes cannot leak.
 */
export function formatGatewayHttpError(
  prefix: string,
  statusCode: number,
  rawBody: string,
  secretToken?: string,
  maxLength: number = MAX_GATEWAY_ERROR_DETAIL_LENGTH,
): string {
  const base = `${prefix} (HTTP ${statusCode})`
  if (typeof rawBody !== 'string' || rawBody.trim().length === 0) {
    return base
  }
  const safeMax = maxLength > 3 ? maxLength : MAX_GATEWAY_ERROR_DETAIL_LENGTH
  const extracted = extractRawErrorDetail(rawBody)
  const redacted = collapseWhitespace(redactSecrets(extracted, secretToken))
  if (!redacted) {
    return base
  }
  if (redacted.length <= safeMax) {
    return `${base}: ${redacted}`
  }
  return `${base}: ${redacted.slice(0, safeMax - 3).trimEnd()}...`
}

/**
 * Decides how an incoming PCM frame should be handled without leaking frames
 * into VAD during async transitions (e.g. `phone_mic_vad` -> `push_to_talk`).
 */
export function resolveAudioFrameAction(
  mode: VoiceCaptureMode,
  desiredMode: VoiceCaptureMode,
  pttActive: boolean,
  pttHeld: boolean,
): AudioFrameAction {
  if (desiredMode !== mode || mode === 'idle') {
    return 'drop'
  }
  if (mode === 'push_to_talk') {
    return pttActive ? 'ptt' : 'drop'
  }
  if (pttHeld) {
    return 'drop'
  }
  return 'vad'
}

/**
 * Determines whether releasing PTT should stop capture and transition back to
 * `'idle'` (releasing the `AUDIO_RECORDING` continuous background task).
 */
export function shouldStopPushToTalkToIdle(
  mode: VoiceCaptureMode,
  desiredMode: VoiceCaptureMode,
  wasHeld: boolean,
): boolean {
  return mode === 'push_to_talk' || desiredMode === 'push_to_talk' || wasHeld
}

/**
 * Monotonic sequence guard ensuring slower/stale STT responses never overwrite
 * a newer `lastTranscript` or `lastError`.
 */
export class TranscriptSequenceGuard {
  private nextSeq: number = 0
  private appliedSeq: number = 0

  begin(): number {
    this.nextSeq += 1
    return this.nextSeq
  }

  shouldApply(seq: number): boolean {
    if (seq <= this.appliedSeq) {
      return false
    }
    this.appliedSeq = seq
    return true
  }

  getLatestSeq(): number {
    return this.nextSeq
  }

  getAppliedSeq(): number {
    return this.appliedSeq
  }
}
