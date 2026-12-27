import { http } from '@kit.NetworkKit'
import { util } from '@kit.ArkTS'
import { hilog } from '@kit.PerformanceAnalysisKit'
import { VoiceGatewayConfig } from './VoiceTypes'

const LOG_DOMAIN = 0x0000
const LOG_TAG = 'LinXVoiceGateway'

const DEFAULT_STT_MODEL = 'whisper-1'
const DEFAULT_TTS_MODEL = 'tts-1'
const DEFAULT_TTS_VOICE = 'alloy'
const DEFAULT_TTS_FORMAT = 'mp3'

export interface SpeechAudioResult {
  buffer: ArrayBuffer
  contentType: string
  fileExtension: string
}

interface TranscriptionJsonPayload {
  text?: string
}

interface SpeechRequestPayload {
  model: string
  voice: string
  input: string
  response_format: string
}

interface RequestHeaders {
  'Content-Type': string
  Authorization?: string
}

function normalizeBaseUrl(raw: string): string {
  const trimmed = raw.trim()
  if (!trimmed.startsWith('https://') && !trimmed.startsWith('http://')) {
    return ''
  }
  let end = trimmed.length
  while (end > 0 && trimmed.charAt(end - 1) === '/') {
    end -= 1
  }
  return trimmed.slice(0, end)
}

function resolveAudioExtension(contentType: string, fallbackFormat: string): string {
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

/**
 * Industry-standard OpenAI-compatible audio HTTP client.
 *
 * Endpoints used:
 * - `POST /v1/audio/transcriptions` (multipart WAV upload)
 * - `POST /v1/audio/speech` (JSON -> binary audio)
 *
 * Security invariant: `authToken` is stored solely in memory on this instance
 * and is never logged, returned, or serialized to WebView snapshots.
 */
export class VoiceGatewayClient {
  private baseUrl: string = ''
  private authToken: string = ''
  private sttModel: string = DEFAULT_STT_MODEL
  private ttsModel: string = DEFAULT_TTS_MODEL
  private ttsVoice: string = DEFAULT_TTS_VOICE
  private ttsFormat: string = DEFAULT_TTS_FORMAT
  private language: string = ''

  configure(config: VoiceGatewayConfig): boolean {
    const normalized = normalizeBaseUrl(config.baseUrl)
    if (!normalized) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Rejected invalid voice gateway URL scheme')
      return false
    }
    this.baseUrl = normalized
    if (typeof config.authToken === 'string') {
      this.authToken = config.authToken.trim()
    }
    this.sttModel = config.sttModel && config.sttModel.trim() ? config.sttModel.trim() : DEFAULT_STT_MODEL
    this.ttsModel = config.ttsModel && config.ttsModel.trim() ? config.ttsModel.trim() : DEFAULT_TTS_MODEL
    this.ttsVoice = config.ttsVoice && config.ttsVoice.trim() ? config.ttsVoice.trim() : DEFAULT_TTS_VOICE
    this.ttsFormat = config.ttsFormat && config.ttsFormat.trim() ? config.ttsFormat.trim() : DEFAULT_TTS_FORMAT
    this.language = config.language ? config.language.trim() : ''
    hilog.info(
      LOG_DOMAIN,
      LOG_TAG,
      'Voice gateway configured (hasAuthToken=%{public}s, sttModel=%{public}s, ttsModel=%{public}s)',
      this.authToken.length > 0 ? 'true' : 'false',
      this.sttModel,
      this.ttsModel,
    )
    return true
  }

  clearAuth(): void {
    this.authToken = ''
  }

  isConfigured(): boolean {
    return this.baseUrl.length > 0
  }

  hasAuthToken(): boolean {
    return this.authToken.length > 0
  }

  private buildHeaders(contentType: string): RequestHeaders {
    const headers: RequestHeaders = {
      'Content-Type': contentType,
    }
    if (this.authToken.length > 0) {
      headers.Authorization = `Bearer ${this.authToken}`
    }
    return headers
  }

  private readTextResponse(result: string | Object | ArrayBuffer): string {
    if (typeof result === 'string') {
      return result
    }
    if (result instanceof ArrayBuffer) {
      const decoder = util.TextDecoder.create('utf-8')
      return decoder.decodeToString(new Uint8Array(result))
    }
    return JSON.stringify(result)
  }

  private readHeaderValue(header: Object, key: string): string {
    try {
      const serialized = JSON.stringify(header)
      const pattern = new RegExp(`"${key}"\\s*:\\s*"([^"]*)"`, 'i')
      const match = serialized.match(pattern)
      if (match && match.length >= 2) {
        return match[1]
      }
    } catch {
      // Ignore non-serializable header objects.
    }
    return ''
  }

  async transcribeWav(wavBuffer: ArrayBuffer): Promise<string> {
    if (!this.isConfigured()) {
      throw new Error('语音网关未配置')
    }
    if (wavBuffer.byteLength <= 44) {
      throw new Error('音频片段为空')
    }

    const endpoint = `${this.baseUrl}/v1/audio/transcriptions`
    const formData: Array<http.MultiFormData> = [
      {
        name: 'file',
        contentType: 'audio/wav',
        remoteFileName: 'segment.wav',
        data: wavBuffer,
      },
      {
        name: 'model',
        contentType: 'text/plain',
        data: this.sttModel,
      },
    ]
    if (this.language.length > 0) {
      formData.push({
        name: 'language',
        contentType: 'text/plain',
        data: this.language,
      })
    }

    const req = http.createHttp()
    try {
      const response = await req.request(endpoint, {
        method: http.RequestMethod.POST,
        header: this.buildHeaders('multipart/form-data'),
        multiFormDataList: formData,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 10000,
        readTimeout: 30000,
      })

      if (response.responseCode < 200 || response.responseCode >= 300) {
        throw new Error(`转写请求失败 (HTTP ${response.responseCode})`)
      }

      const bodyText = this.readTextResponse(response.result).trim()
      if (!bodyText) {
        return ''
      }
      try {
        const parsed = JSON.parse(bodyText) as TranscriptionJsonPayload
        if (parsed && typeof parsed.text === 'string') {
          return parsed.text.trim()
        }
      } catch {
        // Accept plain-text transcription responses from compatible servers.
      }
      return bodyText
    } finally {
      req.destroy()
    }
  }

  async synthesizeSpeech(text: string): Promise<SpeechAudioResult> {
    if (!this.isConfigured()) {
      throw new Error('语音网关未配置')
    }
    const cleanText = text.trim()
    if (!cleanText) {
      throw new Error('播报文本为空')
    }

    const endpoint = `${this.baseUrl}/v1/audio/speech`
    const payload: SpeechRequestPayload = {
      model: this.ttsModel,
      voice: this.ttsVoice,
      input: cleanText,
      response_format: this.ttsFormat,
    }

    const req = http.createHttp()
    try {
      const response = await req.request(endpoint, {
        method: http.RequestMethod.POST,
        header: this.buildHeaders('application/json'),
        extraData: JSON.stringify(payload),
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 10000,
        readTimeout: 30000,
      })

      if (response.responseCode < 200 || response.responseCode >= 300) {
        throw new Error(`语音合成请求失败 (HTTP ${response.responseCode})`)
      }

      if (!(response.result instanceof ArrayBuffer)) {
        throw new Error('语音合成响应格式不是二进制音频')
      }

      const contentType = this.readHeaderValue(response.header, 'content-type')
      return {
        buffer: response.result,
        contentType,
        fileExtension: resolveAudioExtension(contentType, this.ttsFormat),
      }
    } finally {
      req.destroy()
    }
  }
}
