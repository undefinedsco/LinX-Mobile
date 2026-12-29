import { http } from '@kit.NetworkKit'
import { util } from '@kit.ArkTS'
import { hilog } from '@kit.PerformanceAnalysisKit'
import {
  buildGatewayEndpoint,
  extractGatewayOrigin,
  normalizeGatewayBaseUrl,
  resolveAudioExtension,
} from './VoiceGatewayUrl'
import { readHeaderCaseInsensitive } from './VoiceHeaderLookup'
import { buildGatewayRequestHeaders, formatGatewayHttpError } from './VoiceHardening'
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

/**
 * Industry-standard OpenAI-compatible audio HTTP client.
 *
 * Endpoints used:
 * - `POST /v1/audio/transcriptions` (multipart WAV upload)
 * - `POST /v1/audio/speech` (JSON -> binary audio)
 *
 * Security invariants:
 * - `authToken` is stored solely in memory on this instance and is never
 *   logged, returned, or serialized to WebView snapshots.
 * - Changing `baseUrl` (including origin changes) clears any previously stored
 *   `authToken` unless a new token is explicitly supplied in the same call.
 * - Non-loopback cleartext `http://` URLs are rejected.
 */
export class VoiceGatewayClient {
  private baseUrl: string = ''
  private origin: string = ''
  private authToken: string = ''
  private sttModel: string = DEFAULT_STT_MODEL
  private ttsModel: string = DEFAULT_TTS_MODEL
  private ttsVoice: string = DEFAULT_TTS_VOICE
  private ttsFormat: string = DEFAULT_TTS_FORMAT
  private language: string = ''

  configure(config: VoiceGatewayConfig): boolean {
    if (!config || typeof config.baseUrl !== 'string') {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Rejected missing voice gateway URL')
      return false
    }
    const normalized = normalizeGatewayBaseUrl(config.baseUrl)
    if (!normalized) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Rejected invalid voice gateway URL')
      return false
    }
    const nextOrigin = extractGatewayOrigin(normalized)
    const baseChanged = this.baseUrl.length > 0 && (normalized !== this.baseUrl || nextOrigin !== this.origin)
    this.baseUrl = normalized
    this.origin = nextOrigin

    if (typeof config.authToken === 'string') {
      this.authToken = config.authToken.trim()
    } else if (baseChanged) {
      // Never carry a bearer token over to a different gateway URL or origin.
      this.authToken = ''
    }

    this.sttModel = typeof config.sttModel === 'string' && config.sttModel.trim() ? config.sttModel.trim() : DEFAULT_STT_MODEL
    this.ttsModel = typeof config.ttsModel === 'string' && config.ttsModel.trim() ? config.ttsModel.trim() : DEFAULT_TTS_MODEL
    this.ttsVoice = typeof config.ttsVoice === 'string' && config.ttsVoice.trim() ? config.ttsVoice.trim() : DEFAULT_TTS_VOICE
    this.ttsFormat = typeof config.ttsFormat === 'string' && config.ttsFormat.trim() ? config.ttsFormat.trim() : DEFAULT_TTS_FORMAT
    this.language = typeof config.language === 'string' ? config.language.trim() : ''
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

  private extractErrorBodyText(result: string | Object | ArrayBuffer): string {
    try {
      return this.readTextResponse(result)
    } catch {
      return ''
    }
  }

  private readHeaderValue(header: Object): string {
    return readHeaderCaseInsensitive(header, 'content-type')
  }

  async transcribeWav(wavBuffer: ArrayBuffer): Promise<string> {
    if (!this.isConfigured()) {
      throw new Error('语音网关未配置')
    }
    if (wavBuffer.byteLength <= 44) {
      throw new Error('音频片段为空')
    }

    const endpoint = buildGatewayEndpoint(this.baseUrl, '/v1/audio/transcriptions')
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
        header: buildGatewayRequestHeaders(this.authToken, undefined, 'application/json'),
        multiFormDataList: formData,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 10000,
        readTimeout: 30000,
      })

      if (response.responseCode < 200 || response.responseCode >= 300) {
        const errorBody = this.extractErrorBodyText(response.result)
        throw new Error(formatGatewayHttpError('转写请求失败', response.responseCode, errorBody, this.authToken))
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

    const endpoint = buildGatewayEndpoint(this.baseUrl, '/v1/audio/speech')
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
        header: buildGatewayRequestHeaders(this.authToken, 'application/json'),
        extraData: JSON.stringify(payload),
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 10000,
        readTimeout: 30000,
      })

      if (response.responseCode < 200 || response.responseCode >= 300) {
        const errorBody = this.extractErrorBodyText(response.result)
        throw new Error(formatGatewayHttpError('语音合成请求失败', response.responseCode, errorBody, this.authToken))
      }

      if (!(response.result instanceof ArrayBuffer)) {
        throw new Error('语音合成响应格式不是二进制音频')
      }

      const contentType = this.readHeaderValue(response.header)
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
