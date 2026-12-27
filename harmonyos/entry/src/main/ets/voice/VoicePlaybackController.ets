import { audio } from '@kit.AudioKit'
import { common } from '@kit.AbilityKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { fileIo } from '@kit.CoreFileKit'
import { media } from '@kit.MediaKit'
import { hilog } from '@kit.PerformanceAnalysisKit'
import { VoicePlaybackState } from './VoiceTypes'

const LOG_DOMAIN = 0x0000
const LOG_TAG = 'LinXVoicePlayback'

export interface VoicePlaybackCallbacks {
  onStateChange: (state: VoicePlaybackState) => void
}

/**
 * Concise TTS playback controller backed by `@kit.MediaKit` AVPlayer.
 *
 * Uses `STREAM_USAGE_MUSIC` when earphones are in A2DP standby (`phone_mic_vad`)
 * so playback routes cleanly over high-quality A2DP or phone speaker without
 * forcing HFP/SCO. When `earphone_continuous` (SCO) is active, uses
 * `STREAM_USAGE_VOICE_COMMUNICATION` so playback stays on the active call link.
 */
export class VoicePlaybackController {
  private context: common.UIAbilityContext
  private callbacks: VoicePlaybackCallbacks
  private player: media.AVPlayer | null = null
  private activeFileFd: number = -1
  private activeFilePath: string = ''
  private playing: boolean = false
  private lastError: string = ''
  private playbackSeq: number = 0

  constructor(context: common.UIAbilityContext, callbacks: VoicePlaybackCallbacks) {
    this.context = context
    this.callbacks = callbacks
  }

  isPlaying(): boolean {
    return this.playing
  }

  getLastError(): string {
    return this.lastError
  }

  private describeError(err: Object): string {
    const biz = err as BusinessError
    if (biz && typeof biz.code === 'number') {
      return `${biz.code}: ${biz.message ?? ''}`
    }
    return JSON.stringify(err)
  }

  private emitState(): void {
    this.callbacks.onStateChange({
      playing: this.playing,
      lastError: this.lastError,
    })
  }

  private cleanupTempFile(): void {
    if (this.activeFileFd >= 0) {
      try {
        fileIo.closeSync(this.activeFileFd)
      } catch {
        // Ignore close errors during teardown.
      }
      this.activeFileFd = -1
    }
    if (this.activeFilePath) {
      try {
        if (fileIo.accessSync(this.activeFilePath)) {
          fileIo.unlinkSync(this.activeFilePath)
        }
      } catch {
        // Ignore unlink errors during teardown.
      }
      this.activeFilePath = ''
    }
  }

  private async releasePlayer(): Promise<void> {
    const existing = this.player
    this.player = null
    if (existing) {
      try {
        await existing.stop()
      } catch {
        // Player may not be in playing state.
      }
      try {
        await existing.release()
      } catch {
        // Best-effort release.
      }
    }
    this.cleanupTempFile()
  }

  async playBuffer(
    audioBuffer: ArrayBuffer,
    fileExtension: string,
    preferScoStream: boolean,
  ): Promise<boolean> {
    if (audioBuffer.byteLength === 0) {
      this.lastError = 'TTS 音频响应为空'
      this.playing = false
      this.emitState()
      return false
    }

    await this.stop()
    this.playbackSeq += 1
    const seq = this.playbackSeq
    const safeExt = fileExtension.startsWith('.') ? fileExtension : `.${fileExtension || 'mp3'}`
    const tempPath = `${this.context.cacheDir}/linx_tts_${seq}${safeExt}`

    try {
      const writeFile = fileIo.openSync(
        tempPath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC,
      )
      fileIo.writeSync(writeFile.fd, audioBuffer)
      fileIo.closeSync(writeFile.fd)

      const readFile = fileIo.openSync(tempPath, fileIo.OpenMode.READ_ONLY)
      this.activeFilePath = tempPath
      this.activeFileFd = readFile.fd

      const player = await media.createAVPlayer()
      this.player = player
      this.lastError = ''

      player.on('stateChange', (state: media.AVPlayerState) => {
        if (this.player !== player) {
          return
        }
        if (state === 'initialized') {
          const rendererInfo: audio.AudioRendererInfo = {
            usage: preferScoStream
              ? audio.StreamUsage.STREAM_USAGE_VOICE_COMMUNICATION
              : audio.StreamUsage.STREAM_USAGE_MUSIC,
            rendererFlags: 0,
          }
          player.audioRendererInfo = rendererInfo
          player.prepare().catch((err: Object) => {
            hilog.error(LOG_DOMAIN, LOG_TAG, 'AVPlayer prepare failed: %{public}s', this.describeError(err))
          })
        } else if (state === 'prepared') {
          player.play().catch((err: Object) => {
            hilog.error(LOG_DOMAIN, LOG_TAG, 'AVPlayer play failed: %{public}s', this.describeError(err))
          })
        } else if (state === 'playing') {
          this.playing = true
          this.emitState()
        } else if (state === 'completed' || state === 'stopped' || state === 'released') {
          this.playing = false
          this.emitState()
          if (state === 'completed') {
            this.releasePlayer().catch(() => {})
          }
        } else if (state === 'error') {
          this.playing = false
          this.lastError = 'TTS 播放异常'
          this.emitState()
          this.releasePlayer().catch(() => {})
        }
      })

      player.on('error', (err: BusinessError) => {
        if (this.player !== player) {
          return
        }
        hilog.error(LOG_DOMAIN, LOG_TAG, 'AVPlayer error: %{public}d %{public}s', err.code, err.message)
        this.playing = false
        this.lastError = `TTS 播放失败 (${err.code})`
        this.emitState()
        this.releasePlayer().catch(() => {})
      })

      const fdSrc: media.AVFileDescriptor = {
        fd: readFile.fd,
        offset: 0,
        length: audioBuffer.byteLength,
      }
      player.fdSrc = fdSrc
      return true
    } catch (err) {
      this.lastError = `TTS 播放启动失败: ${this.describeError(err)}`
      this.playing = false
      hilog.error(LOG_DOMAIN, LOG_TAG, '%{public}s', this.lastError)
      await this.releasePlayer()
      this.emitState()
      return false
    }
  }

  async stop(): Promise<void> {
    const wasPlaying = this.playing
    this.playing = false
    await this.releasePlayer()
    if (wasPlaying) {
      this.emitState()
    }
  }

  async release(): Promise<void> {
    await this.stop()
  }
}
