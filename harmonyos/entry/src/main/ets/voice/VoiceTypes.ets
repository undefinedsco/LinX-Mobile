/**
 * Shared types for HarmonyOS NEXT dual-mode earphone/phone voice capture
 * and concise TTS playback.
 *
 * Security note: Auth tokens are strictly held in memory inside
 * `VoiceGatewayClient` and are NEVER serialized into status snapshots,
 * WebView events, or logs.
 */

export type VoiceCaptureMode =
  | 'idle'
  | 'phone_mic_vad'
  | 'earphone_continuous'
  | 'push_to_talk'

export type VoicePermissionState = 'unknown' | 'granted' | 'denied'

export type VoiceAudioRoute =
  | 'none'
  | 'phone_mic'
  | 'bluetooth_sco'
  | 'bluetooth_a2dp'
  | 'wired_headset'
  | 'speaker'

export type VoiceSegmentReason = 'vad_silence' | 'max_duration' | 'manual_stop'

export interface VoiceGatewayConfig {
  baseUrl: string
  authToken?: string
  sttModel?: string
  ttsModel?: string
  ttsVoice?: string
  ttsFormat?: string
  language?: string
}

export interface VoiceRouteInfo {
  inputRoute: VoiceAudioRoute
  outputRoute: VoiceAudioRoute
  bluetoothInputAvailable: boolean
  bluetoothOutputAvailable: boolean
  activeInputDeviceName: string
  activeOutputDeviceName: string
}

export interface VoiceSegmentEvent {
  id: string
  mode: VoiceCaptureMode
  inputRoute: VoiceAudioRoute
  durationMs: number
  sampleRate: number
  byteLength: number
  startedAtMs: number
  endedAtMs: number
  reason: VoiceSegmentReason
  transcript?: string
  error?: string
}

export interface VoicePlaybackState {
  playing: boolean
  lastError: string
}

export interface VoiceStatusSnapshot {
  mode: VoiceCaptureMode
  capturing: boolean
  speechActive: boolean
  playing: boolean
  permission: VoicePermissionState
  backgroundTaskActive: boolean
  gatewayConfigured: boolean
  hasAuthToken: boolean
  inputRoute: VoiceAudioRoute
  outputRoute: VoiceAudioRoute
  bluetoothInputAvailable: boolean
  bluetoothOutputAvailable: boolean
  activeInputDeviceName: string
  activeOutputDeviceName: string
  lastRms: number
  segmentCount: number
  lastError: string
  lastTranscript: string
}

export interface VoiceEventPayload {
  type: string
  status: VoiceStatusSnapshot
  segment?: VoiceSegmentEvent
  message?: string
}

export const VOICE_DEFAULT_MODE: VoiceCaptureMode = 'phone_mic_vad'
export const VOICE_SAMPLE_RATE: number = 16000

export function parseVoiceCaptureMode(raw: string): VoiceCaptureMode | null {
  const normalized = raw.trim()
  if (
    normalized === 'idle' ||
    normalized === 'phone_mic_vad' ||
    normalized === 'earphone_continuous' ||
    normalized === 'push_to_talk'
  ) {
    return normalized as VoiceCaptureMode
  }
  return null
}

export function createEmptyRouteInfo(): VoiceRouteInfo {
  return {
    inputRoute: 'none',
    outputRoute: 'none',
    bluetoothInputAvailable: false,
    bluetoothOutputAvailable: false,
    activeInputDeviceName: '',
    activeOutputDeviceName: '',
  }
}

export function formatVoiceModeLabel(mode: VoiceCaptureMode): string {
  if (mode === 'phone_mic_vad') {
    return '手机麦监听(默认)'
  }
  if (mode === 'earphone_continuous') {
    return '耳机持续监听'
  }
  if (mode === 'push_to_talk') {
    return '按住说话'
  }
  return '关闭'
}

export function formatVoiceRouteLabel(route: VoiceAudioRoute): string {
  if (route === 'bluetooth_sco') {
    return '蓝牙耳机(SCO)'
  }
  if (route === 'bluetooth_a2dp') {
    return '蓝牙耳机(A2DP)'
  }
  if (route === 'wired_headset') {
    return '有线耳机'
  }
  if (route === 'phone_mic') {
    return '手机麦克风'
  }
  if (route === 'speaker') {
    return '扬声器'
  }
  return '未就绪'
}
