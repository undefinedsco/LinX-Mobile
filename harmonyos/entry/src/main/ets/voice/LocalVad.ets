/**
 * Pure ArkTS / TypeScript low-power local RMS/energy VAD + RIFF/PCM16 WAV encoder.
 *
 * Intentionally has ZERO HarmonyOS SDK imports so it compiles identically under
 * HarmonyOS NEXT ArkTS strict mode and executes cleanly in `bun test`.
 */

export type VadEndReason = 'vad_silence' | 'max_duration' | 'manual_stop'

export interface LocalVadConfig {
  sampleRate: number
  frameDurationMs: number
  startRmsThreshold: number
  continueRmsThreshold: number
  minSpeechMs: number
  hangoverSilenceMs: number
  preRollMs: number
  maxSegmentMs: number
}

export interface VadSegment {
  pcm16: Int16Array
  sampleRate: number
  durationMs: number
  startedAtMs: number
  endedAtMs: number
  reason: VadEndReason
  peakRms: number
}

export interface VadPushResult {
  segments: VadSegment[]
  speechActive: boolean
  rms: number
}

export function createDefaultVadConfig(sampleRate: number = 16000): LocalVadConfig {
  return {
    sampleRate,
    frameDurationMs: 20,
    startRmsThreshold: 0.022,
    continueRmsThreshold: 0.012,
    minSpeechMs: 260,
    hangoverSilenceMs: 700,
    preRollMs: 240,
    maxSegmentMs: 25000,
  }
}

/**
 * Computes normalized RMS energy in [0, 1] for signed 16-bit PCM samples.
 */
export function computePcm16Rms(samples: Int16Array): number {
  if (samples.length === 0) {
    return 0
  }
  let sumSquares: number = 0
  for (let i = 0; i < samples.length; i++) {
    const normalized = samples[i] / 32768
    sumSquares += normalized * normalized
  }
  return Math.sqrt(sumSquares / samples.length)
}

/**
 * Decodes little-endian signed 16-bit PCM bytes into an Int16Array safely
 * regardless of buffer byte alignment.
 */
export function pcm16BufferToInt16Array(buffer: ArrayBuffer): Int16Array {
  const sampleCount = Math.floor(buffer.byteLength / 2)
  const samples = new Int16Array(sampleCount)
  if (sampleCount === 0) {
    return samples
  }
  const view = new DataView(buffer)
  for (let i = 0; i < sampleCount; i++) {
    samples[i] = view.getInt16(i * 2, true)
  }
  return samples
}

function writeAscii(view: DataView, offset: number, value: string): void {
  for (let i = 0; i < value.length; i++) {
    view.setUint8(offset + i, value.charCodeAt(i))
  }
}

/**
 * Encodes signed 16-bit little-endian PCM samples into a standard 44-byte
 * RIFF/WAVE container suitable for OpenAI-compatible `/v1/audio/transcriptions`.
 */
export function encodePcm16Wav(
  samples: Int16Array,
  sampleRate: number,
  channels: number = 1,
): ArrayBuffer {
  const bitsPerSample: number = 16
  const bytesPerSample: number = bitsPerSample / 8
  const safeChannels: number = channels > 0 ? Math.floor(channels) : 1
  const safeSampleRate: number = sampleRate > 0 ? Math.floor(sampleRate) : 16000
  const dataByteLength: number = samples.length * bytesPerSample
  const byteRate: number = safeSampleRate * safeChannels * bytesPerSample
  const blockAlign: number = safeChannels * bytesPerSample
  const buffer = new ArrayBuffer(44 + dataByteLength)
  const view = new DataView(buffer)

  writeAscii(view, 0, 'RIFF')
  view.setUint32(4, 36 + dataByteLength, true)
  writeAscii(view, 8, 'WAVE')
  writeAscii(view, 12, 'fmt ')
  view.setUint32(16, 16, true) // PCM chunk size
  view.setUint16(20, 1, true) // AudioFormat = 1 (PCM)
  view.setUint16(22, safeChannels, true)
  view.setUint32(24, safeSampleRate, true)
  view.setUint32(28, byteRate, true)
  view.setUint16(32, blockAlign, true)
  view.setUint16(34, bitsPerSample, true)
  writeAscii(view, 36, 'data')
  view.setUint32(40, dataByteLength, true)

  for (let i = 0; i < samples.length; i++) {
    view.setInt16(44 + i * 2, samples[i], true)
  }
  return buffer
}

function concatInt16Chunks(chunks: Int16Array[]): Int16Array {
  let totalLength: number = 0
  for (let i = 0; i < chunks.length; i++) {
    totalLength += chunks[i].length
  }
  const merged = new Int16Array(totalLength)
  let offset: number = 0
  for (let i = 0; i < chunks.length; i++) {
    const chunk = chunks[i]
    merged.set(chunk, offset)
    offset += chunk.length
  }
  return merged
}

function copyInt16Array(source: Int16Array): Int16Array {
  const copy = new Int16Array(source.length)
  copy.set(source)
  return copy
}

export class LocalVad {
  private readonly config: LocalVadConfig
  private readonly maxPreRollSamples: number
  private readonly maxSegmentSamples: number
  private readonly minSpeechSamples: number
  private readonly hangoverSilenceSamples: number

  private preRollChunks: Int16Array[] = []
  private preRollSamples: number = 0

  private activeChunks: Int16Array[] = []
  private activeSamples: number = 0
  private speechSamples: number = 0
  private trailingSilenceSamples: number = 0
  private segmentStartedAtMs: number = 0
  private peakRms: number = 0
  private lastRms: number = 0
  private speechActive: boolean = false

  constructor(config?: LocalVadConfig) {
    this.config = config ? config : createDefaultVadConfig()
    const sr = this.config.sampleRate > 0 ? this.config.sampleRate : 16000
    this.maxPreRollSamples = Math.max(0, Math.round((sr * this.config.preRollMs) / 1000))
    this.maxSegmentSamples = Math.max(1, Math.round((sr * this.config.maxSegmentMs) / 1000))
    this.minSpeechSamples = Math.max(1, Math.round((sr * this.config.minSpeechMs) / 1000))
    this.hangoverSilenceSamples = Math.max(0, Math.round((sr * this.config.hangoverSilenceMs) / 1000))
  }

  getConfig(): LocalVadConfig {
    return this.config
  }

  isSpeechActive(): boolean {
    return this.speechActive
  }

  getLastRms(): number {
    return this.lastRms
  }

  reset(): void {
    this.preRollChunks = []
    this.preRollSamples = 0
    this.activeChunks = []
    this.activeSamples = 0
    this.speechSamples = 0
    this.trailingSilenceSamples = 0
    this.segmentStartedAtMs = 0
    this.peakRms = 0
    this.lastRms = 0
    this.speechActive = false
  }

  private pushPreRoll(chunk: Int16Array): void {
    if (this.maxPreRollSamples <= 0 || chunk.length === 0) {
      return
    }
    this.preRollChunks.push(copyInt16Array(chunk))
    this.preRollSamples += chunk.length

    while (this.preRollSamples > this.maxPreRollSamples && this.preRollChunks.length > 0) {
      const overflow = this.preRollSamples - this.maxPreRollSamples
      const head = this.preRollChunks[0]
      if (head.length <= overflow) {
        this.preRollChunks.shift()
        this.preRollSamples -= head.length
      } else {
        this.preRollChunks[0] = head.slice(overflow)
        this.preRollSamples -= overflow
      }
    }
  }

  private clearActive(): void {
    this.activeChunks = []
    this.activeSamples = 0
    this.speechSamples = 0
    this.trailingSilenceSamples = 0
    this.segmentStartedAtMs = 0
    this.peakRms = 0
    this.speechActive = false
  }

  private finalizeActive(reason: VadEndReason, endedAtMs: number): VadSegment | null {
    const hadEnoughSpeech = this.speechSamples >= this.minSpeechSamples
    if (!hadEnoughSpeech && reason !== 'manual_stop') {
      this.clearActive()
      return null
    }
    if (this.activeSamples === 0) {
      this.clearActive()
      return null
    }
    const merged = concatInt16Chunks(this.activeChunks)
    const durationMs = Math.round((merged.length * 1000) / this.config.sampleRate)
    const startedAtMs = this.segmentStartedAtMs > 0 ? this.segmentStartedAtMs : Math.max(0, endedAtMs - durationMs)
    const segment: VadSegment = {
      pcm16: merged,
      sampleRate: this.config.sampleRate,
      durationMs,
      startedAtMs,
      endedAtMs,
      reason,
      peakRms: this.peakRms,
    }
    this.clearActive()
    return segment
  }

  pushBuffer(buffer: ArrayBuffer, nowMs: number = Date.now()): VadPushResult {
    return this.pushSamples(pcm16BufferToInt16Array(buffer), nowMs)
  }

  pushSamples(samples: Int16Array, nowMs: number = Date.now()): VadPushResult {
    const segments: VadSegment[] = []
    if (samples.length === 0) {
      return {
        segments,
        speechActive: this.speechActive,
        rms: this.lastRms,
      }
    }

    const frameSize = Math.max(1, Math.round((this.config.sampleRate * this.config.frameDurationMs) / 1000))
    const totalMs = (samples.length * 1000) / this.config.sampleRate
    let offset: number = 0

    while (offset < samples.length) {
      const end = Math.min(samples.length, offset + frameSize)
      const frame = samples.subarray(offset, end)
      const frameOffsetMs = (offset * 1000) / this.config.sampleRate
      const frameEndOffsetMs = (end * 1000) / this.config.sampleRate
      const frameEndMs = Math.round(nowMs - totalMs + frameEndOffsetMs)
      const frameStartMs = Math.round(nowMs - totalMs + frameOffsetMs)
      const rms = computePcm16Rms(frame)
      this.lastRms = rms

      if (!this.speechActive) {
        if (rms >= this.config.startRmsThreshold) {
          this.speechActive = true
          const preRollDurationMs = Math.round((this.preRollSamples * 1000) / this.config.sampleRate)
          this.segmentStartedAtMs = Math.max(0, frameStartMs - preRollDurationMs)
          this.activeChunks = []
          this.activeSamples = 0
          for (let i = 0; i < this.preRollChunks.length; i++) {
            const pre = this.preRollChunks[i]
            this.activeChunks.push(pre)
            this.activeSamples += pre.length
          }
          this.preRollChunks = []
          this.preRollSamples = 0

          const copied = copyInt16Array(frame)
          this.activeChunks.push(copied)
          this.activeSamples += copied.length
          this.speechSamples = copied.length
          this.trailingSilenceSamples = 0
          this.peakRms = rms
        } else {
          this.pushPreRoll(frame)
        }
      } else {
        const copied = copyInt16Array(frame)
        this.activeChunks.push(copied)
        this.activeSamples += copied.length
        if (rms > this.peakRms) {
          this.peakRms = rms
        }
        if (rms >= this.config.continueRmsThreshold) {
          this.speechSamples += copied.length
          this.trailingSilenceSamples = 0
        } else {
          this.trailingSilenceSamples += copied.length
        }

        if (this.activeSamples >= this.maxSegmentSamples) {
          const flushed = this.finalizeActive('max_duration', frameEndMs)
          if (flushed) {
            segments.push(flushed)
          }
        } else if (this.trailingSilenceSamples >= this.hangoverSilenceSamples) {
          const ended = this.finalizeActive('vad_silence', frameEndMs)
          if (ended) {
            segments.push(ended)
          }
        }
      }

      offset = end
    }

    return {
      segments,
      speechActive: this.speechActive,
      rms: this.lastRms,
    }
  }

  flush(nowMs: number = Date.now()): VadSegment | null {
    if (!this.speechActive || this.activeSamples === 0) {
      this.clearActive()
      return null
    }
    return this.finalizeActive('manual_stop', nowMs)
  }
}
