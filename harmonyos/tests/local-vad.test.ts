import { describe, expect, test } from 'bun:test'
import { readFileSync } from 'node:fs'
import path from 'node:path'

// Bun treats `.ets` as opaque files; transpile the exact ArkTS source directly as TS.
const localVadEtsPath = path.resolve(import.meta.dir, '../entry/src/main/ets/voice/LocalVad.ets')
const transpiled = new Bun.Transpiler({ loader: 'ts' }).transformSync(
  readFileSync(localVadEtsPath, 'utf8'),
)
const localVadMod = await import(
  `data:text/javascript;base64,${Buffer.from(transpiled, 'utf8').toString('base64')}`
) as {
  computePcm16Rms: (samples: Int16Array) => number
  createDefaultVadConfig: (sampleRate?: number) => {
    sampleRate: number
    frameDurationMs: number
    startRmsThreshold: number
    continueRmsThreshold: number
    minSpeechMs: number
    hangoverSilenceMs: number
    preRollMs: number
    maxSegmentMs: number
  }
  encodePcm16Wav: (samples: Int16Array, sampleRate: number, channels?: number) => ArrayBuffer
  LocalVad: new (config?: ReturnType<typeof createDefaultVadConfig>) => {
    pushSamples: (samples: Int16Array, nowMs?: number) => {
      segments: Array<{
        pcm16: Int16Array
        sampleRate: number
        durationMs: number
        startedAtMs: number
        endedAtMs: number
        reason: 'vad_silence' | 'max_duration' | 'manual_stop'
        peakRms: number
      }>
      speechActive: boolean
      rms: number
    }
    flush: (nowMs?: number) => {
      pcm16: Int16Array
      sampleRate: number
      durationMs: number
      startedAtMs: number
      endedAtMs: number
      reason: 'vad_silence' | 'max_duration' | 'manual_stop'
      peakRms: number
    } | null
    isSpeechActive: () => boolean
  }
  pcm16BufferToInt16Array: (buffer: ArrayBuffer) => Int16Array
}

const {
  computePcm16Rms,
  createDefaultVadConfig,
  encodePcm16Wav,
  LocalVad,
  pcm16BufferToInt16Array,
} = localVadMod

const SAMPLE_RATE = 16000

function makeConstantSamples(durationMs: number, amplitude: number): Int16Array {
  const count = Math.round((SAMPLE_RATE * durationMs) / 1000)
  const samples = new Int16Array(count)
  for (let i = 0; i < count; i++) {
    samples[i] = amplitude
  }
  return samples
}

function makeSineSamples(durationMs: number, amplitude: number, freqHz: number = 440): Int16Array {
  const count = Math.round((SAMPLE_RATE * durationMs) / 1000)
  const samples = new Int16Array(count)
  for (let i = 0; i < count; i++) {
    samples[i] = Math.round(amplitude * Math.sin((2 * Math.PI * freqHz * i) / SAMPLE_RATE))
  }
  return samples
}

function readAscii(view: DataView, offset: number, length: number): string {
  let out = ''
  for (let i = 0; i < length; i++) {
    out += String.fromCharCode(view.getUint8(offset + i))
  }
  return out
}

describe('LocalVad', () => {
  test('computes normalized RMS and decodes little-endian PCM16 safely', () => {
    const silence = makeConstantSamples(20, 0)
    expect(computePcm16Rms(silence)).toBe(0)

    const fullScale = makeConstantSamples(20, 16384)
    expect(computePcm16Rms(fullScale)).toBeCloseTo(0.5, 4)

    const buffer = new ArrayBuffer(4)
    const view = new DataView(buffer)
    view.setInt16(0, -1234, true)
    view.setInt16(2, 5678, true)
    const decoded = pcm16BufferToInt16Array(buffer)
    expect(Array.from(decoded)).toEqual([-1234, 5678])
  })

  test('ignores continuous silence and emits no segments', () => {
    const vad = new LocalVad(createDefaultVadConfig(SAMPLE_RATE))
    const result = vad.pushSamples(makeConstantSamples(2000, 50), 2000)
    expect(result.segments.length).toBe(0)
    expect(result.speechActive).toBe(false)
    expect(vad.flush(2100)).toBeNull()
  })

  test('drops short transient clicks below minSpeechMs', () => {
    const config = createDefaultVadConfig(SAMPLE_RATE)
    const vad = new LocalVad(config)

    vad.pushSamples(makeConstantSamples(200, 0), 200)
    const burst = vad.pushSamples(makeSineSamples(80, 12000), 280)
    expect(burst.speechActive).toBe(true)
    expect(burst.segments.length).toBe(0)

    const tail = vad.pushSamples(makeConstantSamples(800, 0), 1080)
    expect(tail.speechActive).toBe(false)
    expect(tail.segments.length).toBe(0)
  })

  test('captures speech burst with pre-roll and emits segment after hangover silence', () => {
    const config = createDefaultVadConfig(SAMPLE_RATE)
    const vad = new LocalVad(config)

    // 500ms silence -> 240ms pre-roll should be retained
    vad.pushSamples(makeConstantSamples(500, 0), 500)
    // 600ms speech
    const speechRes = vad.pushSamples(makeSineSamples(600, 10000), 1100)
    expect(speechRes.speechActive).toBe(true)
    expect(speechRes.segments.length).toBe(0)

    // 400ms silence (< 700ms hangover) should still hold segment open
    const midSilence = vad.pushSamples(makeConstantSamples(400, 0), 1500)
    expect(midSilence.speechActive).toBe(true)
    expect(midSilence.segments.length).toBe(0)

    // Additional 400ms silence crosses hangover threshold -> emit segment
    const endSilence = vad.pushSamples(makeConstantSamples(400, 0), 1900)
    expect(endSilence.speechActive).toBe(false)
    expect(endSilence.segments.length).toBe(1)

    const seg = endSilence.segments[0]
    expect(seg.reason).toBe('vad_silence')
    expect(seg.sampleRate).toBe(SAMPLE_RATE)
    // Expected: ~240ms pre-roll + 600ms speech + 700ms hangover = ~1540ms
    expect(seg.durationMs).toBeGreaterThanOrEqual(1500)
    expect(seg.durationMs).toBeLessThanOrEqual(1600)
    expect(seg.peakRms).toBeGreaterThan(0.15)
    expect(seg.startedAtMs).toBeLessThanOrEqual(300)
  })

  test('uses hysteresis continueRmsThreshold so softer trailing speech is retained', () => {
    const config = createDefaultVadConfig(SAMPLE_RATE)
    const vad = new LocalVad(config)

    // Loud onset above startRmsThreshold (0.022)
    vad.pushSamples(makeSineSamples(100, 8000), 100)
    // Softer continuation above continueRmsThreshold (0.012) but below startRmsThreshold (0.022)
    // Amplitude 700 sine has RMS ~ 700 / (sqrt(2) * 32768) ≈ 0.0151
    const soft = vad.pushSamples(makeSineSamples(300, 700), 400)
    expect(soft.speechActive).toBe(true)
    expect(soft.segments.length).toBe(0)

    const end = vad.pushSamples(makeConstantSamples(800, 0), 1200)
    expect(end.segments.length).toBe(1)
    expect(end.segments[0].reason).toBe('vad_silence')
  })

  test('force-flushes segment at maxSegmentMs with reason max_duration', () => {
    const config = createDefaultVadConfig(SAMPLE_RATE)
    config.maxSegmentMs = 1000
    config.preRollMs = 100
    const vad = new LocalVad(config)

    const res = vad.pushSamples(makeSineSamples(1200, 9000), 1200)
    expect(res.segments.length).toBe(1)
    expect(res.segments[0].reason).toBe('max_duration')
    expect(res.segments[0].durationMs).toBe(1000)
    expect(res.speechActive).toBe(true)
  })

  test('manual flush returns active speech segment with reason manual_stop', () => {
    const config = createDefaultVadConfig(SAMPLE_RATE)
    const vad = new LocalVad(config)

    vad.pushSamples(makeSineSamples(200, 9000), 200)
    const flushed = vad.flush(220)
    expect(flushed).not.toBeNull()
    expect(flushed!.reason).toBe('manual_stop')
    expect(flushed!.durationMs).toBe(200)
    expect(vad.isSpeechActive()).toBe(false)
  })
})

describe('encodePcm16Wav', () => {
  test('produces a valid 44-byte RIFF/WAVE PCM16 header and matching payload bytes', () => {
    const samples = new Int16Array([0, 1000, -1000, 32767, -32768])
    const wav = encodePcm16Wav(samples, SAMPLE_RATE, 1)

    expect(wav.byteLength).toBe(44 + samples.length * 2)
    const view = new DataView(wav)
    expect(readAscii(view, 0, 4)).toBe('RIFF')
    expect(view.getUint32(4, true)).toBe(36 + samples.length * 2)
    expect(readAscii(view, 8, 4)).toBe('WAVE')
    expect(readAscii(view, 12, 4)).toBe('fmt ')
    expect(view.getUint32(16, true)).toBe(16)
    expect(view.getUint16(20, true)).toBe(1) // PCM
    expect(view.getUint16(22, true)).toBe(1) // mono
    expect(view.getUint32(24, true)).toBe(SAMPLE_RATE)
    expect(view.getUint32(28, true)).toBe(SAMPLE_RATE * 2)
    expect(view.getUint16(32, true)).toBe(2)
    expect(view.getUint16(34, true)).toBe(16)
    expect(readAscii(view, 36, 4)).toBe('data')
    expect(view.getUint32(40, true)).toBe(samples.length * 2)

    for (let i = 0; i < samples.length; i++) {
      expect(view.getInt16(44 + i * 2, true)).toBe(samples[i])
    }
  })
})
