import { common } from '@kit.AbilityKit'
import { webview } from '@kit.ArkWeb'
import { hilog } from '@kit.PerformanceAnalysisKit'
import { AudioCaptureController } from './AudioCaptureController'
import {
  createDefaultVadConfig,
  encodePcm16Wav,
  LocalVad,
  pcm16BufferToInt16Array,
  VadEndReason,
} from './LocalVad'
import { VoiceGatewayClient } from './VoiceGatewayClient'
import {
  resolveAudioFrameAction,
  shouldStopPushToTalkToIdle,
  TranscriptSequenceGuard,
} from './VoiceHardening'
import { VoicePlaybackController } from './VoicePlaybackController'
import {
  createEmptyRouteInfo,
  parseVoiceCaptureMode,
  VOICE_DEFAULT_MODE,
  VOICE_SAMPLE_RATE,
  VoiceCaptureMode,
  VoiceEventPayload,
  VoiceGatewayConfig,
  VoicePermissionState,
  VoicePlaybackState,
  VoiceRouteInfo,
  VoiceSegmentEvent,
  VoiceStatusSnapshot,
} from './VoiceTypes'

const LOG_DOMAIN = 0x0000
const LOG_TAG = 'LinXVoiceBridge'
const ECHO_GUARD_TAIL_MS = 400
const MAX_PTT_SAMPLES = VOICE_SAMPLE_RATE * 30

export const VOICE_BRIDGE_NAME: string = 'LinxVoice'
export const VOICE_BRIDGE_METHODS: Array<string> = [
  'getStatus',
  'setMode',
  'startDefault',
  'stop',
  'beginPushToTalk',
  'endPushToTalk',
  'configureGateway',
  'clearGatewayAuth',
  'speak',
  'stopSpeaking',
]

export interface VoiceJsProxyObject {
  getStatus: () => string
  setMode: (mode: string) => string
  startDefault: () => string
  stop: () => string
  beginPushToTalk: () => string
  endPushToTalk: () => string
  configureGateway: (configJson: string) => string
  clearGatewayAuth: () => string
  speak: (text: string) => string
  stopSpeaking: () => string
}

/**
 * Orchestrates dual-mode audio capture, local low-power RMS VAD, OpenAI-compatible
 * STT/TTS HTTP requests, concise playback, and WebView JSBridge forwarding.
 *
 * Exposed to the hosted LinX Web app as `window.LinxVoice`.
 */
export class VoiceBridge {
  private webController: webview.WebviewController
  private captureController: AudioCaptureController
  private playbackController: VoicePlaybackController
  private gatewayClient: VoiceGatewayClient
  private vad: LocalVad
  private statusListener: ((status: VoiceStatusSnapshot) => void) | null

  private mode: VoiceCaptureMode = 'idle'
  private desiredMode: VoiceCaptureMode = 'idle'
  private modeEpoch: number = 0
  private modeTransitionQueue: Promise<boolean> = Promise.resolve(true)
  private released: boolean = false
  private permission: VoicePermissionState = 'unknown'
  private routeInfo: VoiceRouteInfo = createEmptyRouteInfo()
  private backgroundTaskActive: boolean = false
  private capturing: boolean = false
  private speechActive: boolean = false
  private playing: boolean = false
  private echoGuardUntilMs: number = 0
  private lastRms: number = 0
  private segmentCount: number = 0
  private lastError: string = ''
  private lastTranscript: string = ''

  private pttHeld: boolean = false
  private pttActive: boolean = false
  private pttGeneration: number = 0
  private pttChunks: Int16Array[] = []
  private pttSamples: number = 0
  private pttStartedAtMs: number = 0
  private transcriptGuard: TranscriptSequenceGuard = new TranscriptSequenceGuard()

  constructor(
    context: common.UIAbilityContext,
    webController: webview.WebviewController,
    statusListener?: (status: VoiceStatusSnapshot) => void,
  ) {
    this.webController = webController
    this.statusListener = statusListener ? statusListener : null
    this.vad = new LocalVad(createDefaultVadConfig(VOICE_SAMPLE_RATE))
    this.gatewayClient = new VoiceGatewayClient()

    this.playbackController = new VoicePlaybackController(context, {
      onStateChange: (state: VoicePlaybackState) => {
        const wasPlaying = this.playing
        this.playing = state.playing
        if (state.lastError) {
          this.lastError = state.lastError
        }
        if (wasPlaying && !state.playing) {
          this.echoGuardUntilMs = Date.now() + ECHO_GUARD_TAIL_MS
        }
        this.emitEvent('playback', undefined, state.lastError || undefined)
      },
      isCaptureActive: (): boolean => this.capturing || this.backgroundTaskActive || this.mode !== 'idle',
    })

    this.captureController = new AudioCaptureController(context, {
      onFrame: (buffer: ArrayBuffer) => {
        this.handleAudioFrame(buffer)
      },
      onRouteChange: (route: VoiceRouteInfo) => {
        this.routeInfo = route
        this.emitEvent('route')
      },
      onPermissionChange: (permission: VoicePermissionState) => {
        this.permission = permission
        this.emitEvent('permission')
      },
      onBackgroundTaskChange: (active: boolean) => {
        this.backgroundTaskActive = active
        this.emitEvent('status')
      },
      onError: (message: string) => {
        this.lastError = message
        this.emitEvent('error', undefined, message)
      },
    })
  }

  getProxyObject(): VoiceJsProxyObject {
    return {
      getStatus: (): string => this.getStatusJson(),
      setMode: (mode: string): string => this.requestMode(mode),
      startDefault: (): string => this.requestMode(VOICE_DEFAULT_MODE),
      stop: (): string => this.requestMode('idle'),
      beginPushToTalk: (): string => this.beginPushToTalk(),
      endPushToTalk: (): string => this.endPushToTalk(),
      configureGateway: (configJson: string): string => this.configureGatewayJson(configJson),
      clearGatewayAuth: (): string => this.clearGatewayAuth(),
      speak: (text: string): string => this.requestSpeak(text),
      stopSpeaking: (): string => this.requestStopSpeaking(),
    }
  }

  getSnapshot(): VoiceStatusSnapshot {
    return {
      mode: this.mode,
      capturing: this.capturing,
      speechActive: this.speechActive,
      playing: this.playing,
      permission: this.permission,
      backgroundTaskActive: this.backgroundTaskActive,
      gatewayConfigured: this.gatewayClient.isConfigured(),
      hasAuthToken: this.gatewayClient.hasAuthToken(),
      inputRoute: this.routeInfo.inputRoute,
      outputRoute: this.routeInfo.outputRoute,
      bluetoothInputAvailable: this.routeInfo.bluetoothInputAvailable,
      bluetoothOutputAvailable: this.routeInfo.bluetoothOutputAvailable,
      activeInputDeviceName: this.routeInfo.activeInputDeviceName,
      activeOutputDeviceName: this.routeInfo.activeOutputDeviceName,
      lastRms: this.lastRms,
      segmentCount: this.segmentCount,
      lastError: this.lastError,
      lastTranscript: this.lastTranscript,
    }
  }

  getStatusJson(): string {
    return JSON.stringify(this.getSnapshot())
  }

  private emitEvent(type: string, segment?: VoiceSegmentEvent, message?: string): void {
    const status = this.getSnapshot()
    if (this.statusListener) {
      this.statusListener(status)
    }
    const payload: VoiceEventPayload = {
      type,
      status,
    }
    if (segment) {
      payload.segment = segment
    }
    if (message) {
      payload.message = message
    }
    const serialized = JSON.stringify(payload)
      .replace(/\u2028/g, '\\u2028')
      .replace(/\u2029/g, '\\u2029')
    const script = `(function(){try{var p=${serialized};if(typeof window.__onLinxVoiceEvent==='function'){window.__onLinxVoiceEvent(p);}window.dispatchEvent(new CustomEvent('linx-voice-event',{detail:p}));}catch(_){}})();`
    try {
      this.webController.runJavaScript(script).catch(() => {
        // Ignore if page is navigating or unloading.
      })
    } catch {
      // Ignore if controller is not yet attached.
    }
  }

  private handleAudioFrame(buffer: ArrayBuffer): void {
    const nowMs = Date.now()
    const action = resolveAudioFrameAction(this.mode, this.desiredMode, this.pttActive, this.pttHeld)
    if (action === 'drop') {
      return
    }
    if (action === 'ptt') {
      const samples = pcm16BufferToInt16Array(buffer)
      if (samples.length === 0) {
        return
      }
      this.pttChunks.push(samples)
      this.pttSamples += samples.length
      if (this.pttSamples >= MAX_PTT_SAMPLES) {
        this.finishPushToTalkSegment('max_duration', nowMs)
      }
      return
    }

    // Suppress VAD triggering while TTS playback is active (+ short echo tail).
    // Reset VAD state so pre-playback and post-playback audio cannot be spliced.
    if (this.playing || nowMs < this.echoGuardUntilMs) {
      this.vad.reset()
      if (this.speechActive) {
        this.speechActive = false
        this.emitEvent('vad')
      }
      return
    }

    const result = this.vad.pushBuffer(buffer, nowMs)
    const speechChanged = result.speechActive !== this.speechActive
    this.speechActive = result.speechActive
    this.lastRms = result.rms

    if (speechChanged) {
      this.emitEvent('vad')
    }

    for (let i = 0; i < result.segments.length; i++) {
      const seg = result.segments[i]
      this.dispatchPcmSegment(seg.pcm16, seg.startedAtMs, seg.endedAtMs, seg.reason)
    }
  }

  private finishPushToTalkSegment(reason: VadEndReason, endedAtMs: number): void {
    if (!this.pttActive && this.pttSamples === 0) {
      return
    }
    this.pttActive = false
    this.speechActive = false
    const total = this.pttSamples
    const chunks = this.pttChunks
    const startedAtMs = this.pttStartedAtMs > 0 ? this.pttStartedAtMs : endedAtMs
    this.pttChunks = []
    this.pttSamples = 0
    this.pttStartedAtMs = 0

    if (total === 0) {
      return
    }
    const merged = new Int16Array(total)
    let offset = 0
    for (let i = 0; i < chunks.length; i++) {
      merged.set(chunks[i], offset)
      offset += chunks[i].length
    }
    this.dispatchPcmSegment(merged, startedAtMs, endedAtMs, reason)
  }

  private dispatchPcmSegment(
    samples: Int16Array,
    startedAtMs: number,
    endedAtMs: number,
    reason: VadEndReason,
  ): void {
    const wavBuffer = encodePcm16Wav(samples, VOICE_SAMPLE_RATE, 1)
    const durationMs = Math.round((samples.length * 1000) / VOICE_SAMPLE_RATE)
    this.segmentCount += 1
    const segmentId = `seg-${endedAtMs}-${this.segmentCount}`
    const event: VoiceSegmentEvent = {
      id: segmentId,
      mode: this.mode,
      inputRoute: this.routeInfo.inputRoute,
      durationMs,
      sampleRate: VOICE_SAMPLE_RATE,
      byteLength: wavBuffer.byteLength,
      startedAtMs,
      endedAtMs,
      reason,
    }
    this.emitEvent('segment', event)

    if (!this.gatewayClient.isConfigured()) {
      return
    }

    const requestSeq = this.transcriptGuard.begin()
    this.gatewayClient
      .transcribeWav(wavBuffer)
      .then((text: string) => {
        if (this.released) {
          return
        }
        const isLatest = this.transcriptGuard.shouldApply(requestSeq)
        if (isLatest && text) {
          this.lastTranscript = text
          this.lastError = ''
        }
        const transcriptEvent: VoiceSegmentEvent = {
          id: event.id,
          mode: event.mode,
          inputRoute: event.inputRoute,
          durationMs: event.durationMs,
          sampleRate: event.sampleRate,
          byteLength: event.byteLength,
          startedAtMs: event.startedAtMs,
          endedAtMs: event.endedAtMs,
          reason: event.reason,
          transcript: text,
        }
        this.emitEvent('transcript', transcriptEvent)
      })
      .catch((err: Object) => {
        if (this.released) {
          return
        }
        const message = err instanceof Error ? err.message : '转写失败'
        const isLatest = this.transcriptGuard.shouldApply(requestSeq)
        if (isLatest) {
          this.lastError = message
        }
        hilog.warn(LOG_DOMAIN, LOG_TAG, 'Transcription failed: %{public}s', message)
        const errorEvent: VoiceSegmentEvent = {
          id: event.id,
          mode: event.mode,
          inputRoute: event.inputRoute,
          durationMs: event.durationMs,
          sampleRate: event.sampleRate,
          byteLength: event.byteLength,
          startedAtMs: event.startedAtMs,
          endedAtMs: event.endedAtMs,
          reason: event.reason,
          error: message,
        }
        this.emitEvent('error', errorEvent, message)
      })
  }

  private clearPttBuffers(): void {
    this.pttActive = false
    this.pttChunks = []
    this.pttSamples = 0
    this.pttStartedAtMs = 0
  }

  requestMode(rawMode: string): string {
    if (typeof rawMode !== 'string') {
      this.lastError = '不支持的语音模式参数'
      this.emitEvent('error', undefined, this.lastError)
      return this.getStatusJson()
    }
    const targetMode = parseVoiceCaptureMode(rawMode)
    if (!targetMode) {
      this.lastError = `不支持的语音模式: ${rawMode}`
      this.emitEvent('error', undefined, this.lastError)
      return this.getStatusJson()
    }
    this.switchMode(targetMode).catch(() => {
      // Errors are emitted through callbacks/status snapshot.
    })
    return this.getStatusJson()
  }

  switchMode(targetMode: VoiceCaptureMode): Promise<boolean> {
    if (this.released) {
      return Promise.resolve(false)
    }
    this.modeEpoch += 1
    const epoch = this.modeEpoch
    this.desiredMode = targetMode
    this.lastError = ''

    if (targetMode === 'idle') {
      this.pttGeneration += 1
      this.pttHeld = false
      // Immediately cancel any in-flight capture start so mic & background task cannot leak.
      this.captureController.stop().catch(() => {})
    } else if (targetMode === 'push_to_talk') {
      // Immediately reset VAD so frames cannot trigger speech detection during async mode switch.
      this.vad.reset()
    }

    const next = this.modeTransitionQueue.then(async (): Promise<boolean> => {
      if (this.released || epoch !== this.modeEpoch) {
        return false
      }
      return await this.runModeTransition(targetMode, epoch)
    })
    this.modeTransitionQueue = next.catch((): boolean => false)
    return next
  }

  private async runModeTransition(targetMode: VoiceCaptureMode, epoch: number): Promise<boolean> {
    if (targetMode === 'idle') {
      const flushed = this.vad.flush(Date.now())
      if (flushed) {
        this.dispatchPcmSegment(flushed.pcm16, flushed.startedAtMs, flushed.endedAtMs, flushed.reason)
      }
      if (this.pttActive || this.pttSamples > 0) {
        this.finishPushToTalkSegment('manual_stop', Date.now())
      }
      this.vad.reset()
      this.clearPttBuffers()
      this.speechActive = false
      this.capturing = false
      this.mode = 'idle'
      await this.captureController.stop()
      if (!this.released && epoch === this.modeEpoch) {
        this.emitEvent('status')
      }
      return true
    }

    if (targetMode === 'push_to_talk') {
      this.vad.reset()
      this.speechActive = false
      if (!this.pttHeld) {
        this.clearPttBuffers()
      }
      const started = await this.captureController.start('push_to_talk')
      if (this.released || epoch !== this.modeEpoch) {
        if (started && this.desiredMode === 'idle') {
          await this.captureController.stop()
        }
        return false
      }
      this.capturing = started
      this.mode = started ? 'push_to_talk' : 'idle'
      this.emitEvent('status')
      return started
    }

    this.pttGeneration += 1
    this.pttHeld = false
    this.clearPttBuffers()
    this.vad.reset()
    const started = await this.captureController.start(targetMode)
    if (this.released || epoch !== this.modeEpoch) {
      if (started && this.desiredMode === 'idle') {
        await this.captureController.stop()
      }
      return false
    }
    this.capturing = started
    this.mode = started ? targetMode : 'idle'
    this.emitEvent('status')
    return started
  }

  beginPushToTalk(): string {
    if (this.released) {
      return this.getStatusJson()
    }
    this.pttGeneration += 1
    const gen = this.pttGeneration
    this.pttHeld = true
    this.pttChunks = []
    this.pttSamples = 0
    this.pttStartedAtMs = Date.now()
    this.vad.reset()

    const alreadyReady =
      this.mode === 'push_to_talk' &&
      this.desiredMode === 'push_to_talk' &&
      this.capturing

    if (!alreadyReady) {
      // Wait for push_to_talk capture to become active before accepting PTT frames.
      this.pttActive = false
      this.speechActive = false
      this.switchMode('push_to_talk').then((started: boolean) => {
        if (this.released || !this.pttHeld || this.pttGeneration !== gen) {
          if (started && !this.pttHeld && !this.released) {
            this.clearPttBuffers()
            this.speechActive = false
            this.switchMode('idle').catch(() => {})
          }
          return
        }
        if (started) {
          this.pttActive = true
          this.pttStartedAtMs = Date.now()
          this.speechActive = true
          this.emitEvent('vad')
        } else {
          this.pttHeld = false
          this.clearPttBuffers()
          this.speechActive = false
          this.emitEvent('vad')
        }
      }).catch(() => {
        if (this.pttGeneration === gen) {
          this.pttHeld = false
          this.clearPttBuffers()
          this.speechActive = false
        }
      })
    } else {
      this.pttActive = true
      this.speechActive = true
      this.emitEvent('vad')
    }
    return this.getStatusJson()
  }

  endPushToTalk(): string {
    this.pttGeneration += 1
    const wasHeld = this.pttHeld
    const shouldStopToIdle = shouldStopPushToTalkToIdle(this.mode, this.desiredMode, wasHeld)
    this.pttHeld = false
    if (this.pttActive || this.pttSamples > 0) {
      this.finishPushToTalkSegment('manual_stop', Date.now())
      this.emitEvent('vad')
    } else if (wasHeld) {
      this.clearPttBuffers()
      this.speechActive = false
      this.emitEvent('vad')
    }
    if (shouldStopToIdle) {
      this.switchMode('idle').catch(() => {
        // Errors are emitted through callbacks/status snapshot.
      })
    }
    return this.getStatusJson()
  }

  configureGateway(config: VoiceGatewayConfig): boolean {
    const ok = this.gatewayClient.configure(config)
    if (!ok) {
      this.lastError = '语音网关地址无效（仅支持 https:// 或本机 loopback http://）'
      this.emitEvent('error', undefined, this.lastError)
      return false
    }
    this.lastError = ''
    this.emitEvent('status')
    return true
  }

  configureGatewayJson(configJson: string): string {
    if (typeof configJson !== 'string') {
      this.lastError = '语音网关配置参数无效'
      this.emitEvent('error', undefined, this.lastError)
      return this.getStatusJson()
    }
    try {
      const parsed = JSON.parse(configJson) as VoiceGatewayConfig
      this.configureGateway(parsed)
    } catch {
      this.lastError = '语音网关配置 JSON 解析失败'
      this.emitEvent('error', undefined, this.lastError)
    }
    return this.getStatusJson()
  }

  clearGatewayAuth(): string {
    this.gatewayClient.clearAuth()
    this.emitEvent('status')
    return this.getStatusJson()
  }

  requestSpeak(text: string): string {
    if (typeof text !== 'string') {
      this.lastError = '播报文本参数无效'
      this.emitEvent('error', undefined, this.lastError)
      return this.getStatusJson()
    }
    this.speak(text).catch(() => {
      // Errors are emitted through callbacks/status snapshot.
    })
    return this.getStatusJson()
  }

  async speak(text: string): Promise<boolean> {
    if (this.released || typeof text !== 'string') {
      return false
    }
    const cleanText = text.trim()
    if (!cleanText) {
      return false
    }
    if (!this.gatewayClient.isConfigured()) {
      this.lastError = '语音网关未配置，无法播报'
      this.emitEvent('error', undefined, this.lastError)
      return false
    }
    try {
      const result = await this.gatewayClient.synthesizeSpeech(cleanText)
      if (this.released) {
        return false
      }
      const preferSco = this.mode === 'earphone_continuous'
      return await this.playbackController.playBuffer(result.buffer, result.fileExtension, preferSco)
    } catch (err) {
      const message = err instanceof Error ? err.message : '语音合成失败'
      this.lastError = message
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'TTS synthesis failed: %{public}s', message)
      this.emitEvent('error', undefined, message)
      return false
    }
  }

  requestStopSpeaking(): string {
    this.playbackController.stop().catch(() => {})
    return this.getStatusJson()
  }

  async release(): Promise<void> {
    this.released = true
    this.modeEpoch += 1
    this.desiredMode = 'idle'
    this.pttGeneration += 1
    this.pttHeld = false
    this.clearPttBuffers()
    this.speechActive = false
    this.capturing = false
    this.mode = 'idle'
    this.vad.reset()
    await this.playbackController.release()
    await this.captureController.release()
  }
}
