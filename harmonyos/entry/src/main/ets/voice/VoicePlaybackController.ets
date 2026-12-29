import { audio } from '@kit.AudioKit'
import { common, wantAgent } from '@kit.AbilityKit'
import { backgroundTaskManager } from '@kit.BackgroundTasksKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { fileIo } from '@kit.CoreFileKit'
import { media } from '@kit.MediaKit'
import { hilog } from '@kit.PerformanceAnalysisKit'
import { VoicePlaybackState } from './VoiceTypes'

const LOG_DOMAIN = 0x0000
const LOG_TAG = 'LinXVoicePlayback'

export interface VoicePlaybackCallbacks {
  onStateChange: (state: VoicePlaybackState) => void
  isCaptureActive?: () => boolean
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
  private playbackBackgroundTaskActive: boolean = false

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

  private cleanupTempFileAt(path: string, fd: number): void {
    if (fd >= 0) {
      try {
        fileIo.closeSync(fd)
      } catch {
        // Ignore close errors during teardown.
      }
    }
    if (path) {
      try {
        if (fileIo.accessSync(path)) {
          fileIo.unlinkSync(path)
        }
      } catch {
        // Ignore unlink errors during teardown.
      }
    }
  }

  private cleanupTempFile(): void {
    const fd = this.activeFileFd
    const path = this.activeFilePath
    this.activeFileFd = -1
    this.activeFilePath = ''
    this.cleanupTempFileAt(path, fd)
  }

  private isCaptureActive(): boolean {
    if (this.callbacks.isCaptureActive) {
      return this.callbacks.isCaptureActive()
    }
    return false
  }

  private async startPlaybackBackgroundTask(seq: number): Promise<void> {
    if (this.playbackBackgroundTaskActive || this.playbackSeq !== seq || this.isCaptureActive()) {
      return
    }
    try {
      const info: wantAgent.WantAgentInfo = {
        wants: [
          {
            bundleName: this.context.abilityInfo.bundleName,
            abilityName: this.context.abilityInfo.name,
          },
        ],
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
      }
      const agent = await wantAgent.getWantAgent(info)
      if (this.playbackSeq !== seq || this.isCaptureActive()) {
        return
      }
      await backgroundTaskManager.startBackgroundRunning(
        this.context,
        backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK,
        agent,
      )
      if (this.playbackSeq !== seq) {
        if (!this.isCaptureActive()) {
          try {
            await backgroundTaskManager.stopBackgroundRunning(this.context)
          } catch {
            // Best-effort cleanup.
          }
        }
        this.playbackBackgroundTaskActive = false
        return
      }
      this.playbackBackgroundTaskActive = true
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Background AUDIO_PLAYBACK task started')
    } catch (err) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Playback background task start skipped: %{public}s', this.describeError(err))
      this.playbackBackgroundTaskActive = false
    }
  }

  private async stopPlaybackBackgroundTask(): Promise<void> {
    if (!this.playbackBackgroundTaskActive) {
      return
    }
    this.playbackBackgroundTaskActive = false
    // Do not tear down the ability's shared continuous task slot if capture is now active.
    if (this.isCaptureActive()) {
      return
    }
    try {
      await backgroundTaskManager.stopBackgroundRunning(this.context)
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Background AUDIO_PLAYBACK task stopped')
    } catch (err) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Playback background task stop skipped: %{public}s', this.describeError(err))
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
    await this.stopPlaybackBackgroundTask()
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
    let writeFd: number = -1
    let readFd: number = -1
    let localPlayer: media.AVPlayer | null = null

    this.activeFilePath = tempPath
    try {
      const writeFile = fileIo.openSync(
        tempPath,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC,
      )
      writeFd = writeFile.fd
      try {
        fileIo.writeSync(writeFd, audioBuffer)
      } finally {
        try {
          fileIo.closeSync(writeFd)
        } catch {
          // Ignore close error on write fd.
        }
        writeFd = -1
      }

      if (this.playbackSeq !== seq) {
        this.cleanupTempFileAt(tempPath, -1)
        if (this.activeFilePath === tempPath) {
          this.activeFilePath = ''
        }
        return false
      }

      const readFile = fileIo.openSync(tempPath, fileIo.OpenMode.READ_ONLY)
      readFd = readFile.fd
      this.activeFileFd = readFd

      const player = await media.createAVPlayer()
      localPlayer = player
      if (this.playbackSeq !== seq) {
        try {
          await player.release()
        } catch {
          // Best-effort release of superseded player.
        }
        if (this.activeFilePath === tempPath) {
          this.cleanupTempFile()
        } else {
          this.cleanupTempFileAt(tempPath, readFd)
        }
        return false
      }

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
            if (this.player !== player) {
              return
            }
            hilog.error(LOG_DOMAIN, LOG_TAG, 'AVPlayer prepare failed: %{public}s', this.describeError(err))
            this.playing = false
            this.lastError = 'TTS 准备播放失败'
            this.emitState()
            this.releasePlayer().catch(() => {})
          })
        } else if (state === 'prepared') {
          this.startPlaybackBackgroundTask(seq).then(() => {
            if (this.player !== player || this.playbackSeq !== seq) {
              return
            }
            player.play().catch((err: Object) => {
              if (this.player !== player) {
                return
              }
              hilog.error(LOG_DOMAIN, LOG_TAG, 'AVPlayer play failed: %{public}s', this.describeError(err))
              this.playing = false
              this.lastError = 'TTS 启动播放失败'
              this.emitState()
              this.releasePlayer().catch(() => {})
            })
          })
        } else if (state === 'playing') {
          this.playing = true
          this.emitState()
        } else if (state === 'completed' || state === 'stopped' || state === 'released') {
          this.playing = false
          this.emitState()
          if (state === 'completed') {
            this.releasePlayer().catch(() => {})
          } else {
            this.stopPlaybackBackgroundTask().catch(() => {})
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
      if (this.playbackSeq === seq) {
        this.lastError = `TTS 播放启动失败: ${this.describeError(err)}`
        this.playing = false
        hilog.error(LOG_DOMAIN, LOG_TAG, '%{public}s', this.lastError)
        await this.releasePlayer()
        this.emitState()
      } else {
        if (localPlayer) {
          try {
            await localPlayer.release()
          } catch {
            // Best-effort release.
          }
        }
        this.cleanupTempFileAt(tempPath, readFd)
      }
      return false
    } finally {
      if (writeFd >= 0) {
        try {
          fileIo.closeSync(writeFd)
        } catch {
          // Ignore close error on write fd.
        }
      }
      if (this.playbackSeq !== seq && !this.playing) {
        await this.stopPlaybackBackgroundTask()
      }
    }
  }

  async stop(): Promise<void> {
    this.playbackSeq += 1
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
