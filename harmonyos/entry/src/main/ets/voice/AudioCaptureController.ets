import { audio } from '@kit.AudioKit'
import { abilityAccessCtrl, common, Permissions, wantAgent } from '@kit.AbilityKit'
import { backgroundTaskManager } from '@kit.BackgroundTasksKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { hilog } from '@kit.PerformanceAnalysisKit'
import {
  createEmptyRouteInfo,
  VOICE_SAMPLE_RATE,
  VoiceAudioRoute,
  VoiceCaptureMode,
  VoicePermissionState,
  VoiceRouteInfo,
} from './VoiceTypes'

const LOG_DOMAIN = 0x0000
const LOG_TAG = 'LinXAudioCapture'
const MIC_PERMISSION: Permissions = 'ohos.permission.MICROPHONE'

export interface AudioCaptureCallbacks {
  onFrame: (buffer: ArrayBuffer) => void
  onRouteChange: (route: VoiceRouteInfo) => void
  onPermissionChange: (permission: VoicePermissionState) => void
  onBackgroundTaskChange: (active: boolean) => void
  onError: (message: string) => void
}

function mapDeviceTypeToRoute(deviceType: audio.DeviceType, isInput: boolean): VoiceAudioRoute {
  if (deviceType === audio.DeviceType.BLUETOOTH_SCO) {
    return 'bluetooth_sco'
  }
  if (deviceType === audio.DeviceType.BLUETOOTH_A2DP) {
    return 'bluetooth_a2dp'
  }
  if (
    deviceType === audio.DeviceType.WIRED_HEADSET ||
    deviceType === audio.DeviceType.WIRED_HEADPHONES ||
    deviceType === audio.DeviceType.USB_HEADSET
  ) {
    return 'wired_headset'
  }
  if (deviceType === audio.DeviceType.MIC) {
    return 'phone_mic'
  }
  if (deviceType === audio.DeviceType.SPEAKER || deviceType === audio.DeviceType.EARPIECE) {
    return isInput ? 'phone_mic' : 'speaker'
  }
  return 'none'
}

/**
 * Dual-mode HarmonyOS NEXT audio capture controller (API 12+ compatible).
 *
 * - `phone_mic_vad` (default): Uses `SOURCE_TYPE_VOICE_RECOGNITION` on the phone
 *   far-field microphone array without opening Bluetooth HFP/SCO, keeping TWS
 *   earphones in low-power A2DP standby for concise TTS reply playback.
 * - `earphone_continuous`: Uses `SOURCE_TYPE_VOICE_COMMUNICATION` so HarmonyOS
 *   activates Bluetooth HFP/SCO when earphones are connected (useful when the
 *   phone is in a pocket or bag).
 * - `push_to_talk`: Uses `SOURCE_TYPE_VOICE_RECOGNITION` for instant low-latency
 *   capture without waiting for SCO link setup.
 *
 * Note: On API 21+, `AudioSessionManager.selectMediaInputDevice()` and
 * `setBluetoothAndNearlinkPreferredRecordCategory()` can further refine explicit
 * input selection without changing the interface exposed here.
 */
export class AudioCaptureController {
  private context: common.UIAbilityContext
  private callbacks: AudioCaptureCallbacks
  private capturer: audio.AudioCapturer | null = null
  private routingManager: audio.AudioRoutingManager | null = null
  private deviceChangeHandler: ((action: audio.DeviceChangeAction) => void) | null = null
  private capturing: boolean = false
  private currentMode: VoiceCaptureMode = 'idle'
  private permissionState: VoicePermissionState = 'unknown'
  private backgroundTaskActive: boolean = false
  private routeInfo: VoiceRouteInfo = createEmptyRouteInfo()
  private transitionEpoch: number = 0
  private communicationDeviceHintApplied: boolean = false
  private previousSpeakerCommActive: boolean = false
  private released: boolean = false

  constructor(context: common.UIAbilityContext, callbacks: AudioCaptureCallbacks) {
    this.context = context
    this.callbacks = callbacks
    this.initRoutingObserver()
    this.checkPermissionStatus()
  }

  private initRoutingObserver(): void {
    try {
      const audioManager = audio.getAudioManager()
      this.routingManager = audioManager.getRoutingManager()
      this.deviceChangeHandler = (_action: audio.DeviceChangeAction) => {
        this.refreshRouteInfo()
      }
      this.routingManager.on('deviceChange', audio.DeviceFlag.ALL_DEVICES_FLAG, this.deviceChangeHandler)
      this.refreshRouteInfo()
    } catch (err) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Routing observer unavailable: %{public}s', this.describeError(err))
    }
  }

  private describeError(err: Object): string {
    const biz = err as BusinessError
    if (biz && typeof biz.code === 'number') {
      return `${biz.code}: ${biz.message ?? ''}`
    }
    return JSON.stringify(err)
  }

  private checkPermissionStatus(): VoicePermissionState {
    try {
      const atManager = abilityAccessCtrl.createAtManager()
      const tokenId = this.context.applicationInfo.accessTokenId
      const status = atManager.checkAccessTokenSync(tokenId, MIC_PERMISSION)
      if (status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
        this.permissionState = 'granted'
      } else if (status === abilityAccessCtrl.GrantStatus.PERMISSION_DENIED) {
        this.permissionState = 'denied'
      } else {
        this.permissionState = 'unknown'
      }
    } catch {
      this.permissionState = 'unknown'
    }
    this.callbacks.onPermissionChange(this.permissionState)
    return this.permissionState
  }

  async ensureMicrophonePermission(): Promise<boolean> {
    try {
      const atManager = abilityAccessCtrl.createAtManager()
      const tokenId = this.context.applicationInfo.accessTokenId
      // Always re-check access token so revocations in system Settings are detected immediately.
      const current = atManager.checkAccessTokenSync(tokenId, MIC_PERMISSION)
      if (current === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
        this.permissionState = 'granted'
        this.callbacks.onPermissionChange(this.permissionState)
        return true
      }
      if (current === abilityAccessCtrl.GrantStatus.PERMISSION_DENIED) {
        this.permissionState = 'denied'
        this.callbacks.onPermissionChange(this.permissionState)
      }
      const result = await atManager.requestPermissionsFromUser(this.context, [MIC_PERMISSION])
      const granted =
        result.authResults.length > 0 &&
        result.authResults[0] === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED
      this.permissionState = granted ? 'granted' : 'denied'
      this.callbacks.onPermissionChange(this.permissionState)
      return granted
    } catch (err) {
      hilog.error(LOG_DOMAIN, LOG_TAG, 'Microphone permission request failed: %{public}s', this.describeError(err))
      this.permissionState = 'denied'
      this.callbacks.onPermissionChange(this.permissionState)
      return false
    }
  }

  getPermissionState(): VoicePermissionState {
    return this.permissionState
  }

  isCapturing(): boolean {
    return this.capturing
  }

  isBackgroundTaskActive(): boolean {
    return this.backgroundTaskActive
  }

  getRouteInfo(): VoiceRouteInfo {
    return this.routeInfo
  }

  refreshRouteInfo(): VoiceRouteInfo {
    const info: VoiceRouteInfo = createEmptyRouteInfo()
    try {
      if (this.routingManager) {
        const devices = this.routingManager.getDevicesSync(audio.DeviceFlag.ALL_DEVICES_FLAG)
        for (let i = 0; i < devices.length; i++) {
          const device = devices[i]
          if (device.deviceType === audio.DeviceType.BLUETOOTH_SCO) {
            info.bluetoothInputAvailable = true
            info.bluetoothOutputAvailable = true
          } else if (device.deviceType === audio.DeviceType.BLUETOOTH_A2DP) {
            info.bluetoothOutputAvailable = true
          }
          if (device.deviceRole === audio.DeviceRole.INPUT_DEVICE && info.inputRoute === 'none') {
            info.inputRoute = mapDeviceTypeToRoute(device.deviceType, true)
            info.activeInputDeviceName = device.name ?? ''
          } else if (device.deviceRole === audio.DeviceRole.OUTPUT_DEVICE) {
            const candidate = mapDeviceTypeToRoute(device.deviceType, false)
            if (
              info.outputRoute === 'none' ||
              candidate === 'bluetooth_a2dp' ||
              candidate === 'bluetooth_sco' ||
              candidate === 'wired_headset'
            ) {
              info.outputRoute = candidate
              info.activeOutputDeviceName = device.name ?? ''
            }
          }
        }
      }

      if (this.capturer) {
        const activeInputs = this.capturer.getCurrentInputDevices()
        if (activeInputs.length > 0) {
          info.inputRoute = mapDeviceTypeToRoute(activeInputs[0].deviceType, true)
          info.activeInputDeviceName = activeInputs[0].name ?? ''
        }
      }
    } catch (err) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Failed to inspect audio devices: %{public}s', this.describeError(err))
    }

    if (info.inputRoute === 'none' && this.currentMode === 'phone_mic_vad') {
      info.inputRoute = 'phone_mic'
    }
    this.routeInfo = info
    this.callbacks.onRouteChange(info)
    return info
  }

  private async startBackgroundTask(epoch: number): Promise<void> {
    if (this.backgroundTaskActive || this.transitionEpoch !== epoch || this.released) {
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
      if (this.transitionEpoch !== epoch || this.released) {
        return
      }
      await backgroundTaskManager.startBackgroundRunning(
        this.context,
        backgroundTaskManager.BackgroundMode.AUDIO_RECORDING,
        agent,
      )
      if (this.transitionEpoch !== epoch || this.released) {
        // Superseded while awaiting startBackgroundRunning; stop immediately so task cannot leak.
        try {
          await backgroundTaskManager.stopBackgroundRunning(this.context)
        } catch {
          // Best-effort cleanup.
        }
        this.backgroundTaskActive = false
        this.callbacks.onBackgroundTaskChange(false)
        return
      }
      this.backgroundTaskActive = true
      this.callbacks.onBackgroundTaskChange(true)
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Background AUDIO_RECORDING task started')
    } catch (err) {
      // Foreground capture can still proceed if continuous task is rejected by system policy.
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Background task start skipped: %{public}s', this.describeError(err))
      this.backgroundTaskActive = false
      this.callbacks.onBackgroundTaskChange(false)
    }
  }

  private async stopBackgroundTask(): Promise<void> {
    if (!this.backgroundTaskActive) {
      return
    }
    try {
      await backgroundTaskManager.stopBackgroundRunning(this.context)
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Background AUDIO_RECORDING task stopped')
    } catch (err) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Background task stop skipped: %{public}s', this.describeError(err))
    } finally {
      this.backgroundTaskActive = false
      this.callbacks.onBackgroundTaskChange(false)
    }
  }

  private async configureRoutingForMode(mode: VoiceCaptureMode): Promise<void> {
    if (!this.routingManager) {
      return
    }
    try {
      if (mode === 'earphone_continuous') {
        if (!this.communicationDeviceHintApplied) {
          try {
            this.previousSpeakerCommActive = await this.routingManager.isCommunicationDeviceActive(
              audio.CommunicationDeviceType.SPEAKER,
            )
          } catch {
            this.previousSpeakerCommActive = false
          }
        }
        // Deactivate forced speaker so HarmonyOS routes VOICE_COMMUNICATION capture to BT SCO when available.
        await this.routingManager.setCommunicationDevice(audio.CommunicationDeviceType.SPEAKER, false)
        this.communicationDeviceHintApplied = true
      } else if (this.communicationDeviceHintApplied) {
        await this.resetCommunicationDevice()
      }
    } catch (err) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Routing hint skipped: %{public}s', this.describeError(err))
    }
  }

  private async resetCommunicationDevice(): Promise<void> {
    if (!this.routingManager || !this.communicationDeviceHintApplied) {
      return
    }
    const restoreSpeaker = this.previousSpeakerCommActive
    this.communicationDeviceHintApplied = false
    this.previousSpeakerCommActive = false
    try {
      await this.routingManager.setCommunicationDevice(audio.CommunicationDeviceType.SPEAKER, restoreSpeaker)
    } catch (err) {
      hilog.warn(LOG_DOMAIN, LOG_TAG, 'Communication device reset skipped: %{public}s', this.describeError(err))
    }
  }

  private resolveSourceType(mode: VoiceCaptureMode): audio.SourceType {
    if (mode === 'earphone_continuous') {
      return audio.SourceType.SOURCE_TYPE_VOICE_COMMUNICATION
    }
    return audio.SourceType.SOURCE_TYPE_VOICE_RECOGNITION
  }

  private async destroyCapturerInstance(instance: audio.AudioCapturer): Promise<void> {
    try {
      instance.off('readData')
    } catch {
      // Best-effort listener cleanup.
    }
    try {
      await instance.stop()
    } catch {
      // Capturer may already be stopped/released.
    }
    try {
      await instance.release()
    } catch {
      // Best-effort release.
    }
  }

  async start(mode: VoiceCaptureMode): Promise<boolean> {
    if (mode === 'idle') {
      await this.stop()
      return true
    }
    if (this.released) {
      return false
    }

    this.transitionEpoch += 1
    const epoch = this.transitionEpoch
    let localCapturer: audio.AudioCapturer | null = null

    try {
      const granted = await this.ensureMicrophonePermission()
      if (this.transitionEpoch !== epoch || this.released) {
        return false
      }
      if (!granted) {
        this.callbacks.onError('未授予麦克风权限')
        return false
      }

      if (this.capturer && this.capturing && this.currentMode === mode) {
        this.refreshRouteInfo()
        return true
      }

      await this.teardownCapturer()
      if (this.transitionEpoch !== epoch || this.released) {
        return false
      }

      this.currentMode = mode
      await this.configureRoutingForMode(mode)
      if (this.transitionEpoch !== epoch || this.released) {
        await this.resetCommunicationDevice()
        this.currentMode = 'idle'
        return false
      }

      const streamInfo: audio.AudioStreamInfo = {
        samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
        channels: audio.AudioChannel.CHANNEL_1,
        sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
        encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW,
      }
      const capturerInfo: audio.AudioCapturerInfo = {
        source: this.resolveSourceType(mode),
        capturerFlags: 0,
      }
      const options: audio.AudioCapturerOptions = {
        streamInfo,
        capturerInfo,
      }

      const capturer = await audio.createAudioCapturer(options)
      localCapturer = capturer
      if (this.transitionEpoch !== epoch || this.released) {
        await this.destroyCapturerInstance(capturer)
        localCapturer = null
        await this.resetCommunicationDevice()
        this.currentMode = 'idle'
        return false
      }

      this.capturer = capturer
      capturer.on('readData', (buffer: ArrayBuffer) => {
        if (this.capturing && this.capturer === capturer && buffer.byteLength > 0) {
          this.callbacks.onFrame(buffer)
        }
      })

      await capturer.start()
      if (this.transitionEpoch !== epoch || this.released || this.capturer !== capturer) {
        if (this.capturer === capturer) {
          this.capturer = null
          this.capturing = false
        }
        await this.destroyCapturerInstance(capturer)
        localCapturer = null
        await this.stopBackgroundTask()
        await this.resetCommunicationDevice()
        this.currentMode = 'idle'
        return false
      }

      this.capturing = true
      await this.startBackgroundTask(epoch)
      if (this.transitionEpoch !== epoch || this.released) {
        await this.teardownCapturer()
        await this.stopBackgroundTask()
        await this.resetCommunicationDevice()
        this.currentMode = 'idle'
        return false
      }

      this.refreshRouteInfo()
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Capture started mode=%{public}s sampleRate=%{public}d', mode, VOICE_SAMPLE_RATE)
      return true
    } catch (err) {
      if (localCapturer) {
        if (this.capturer === localCapturer) {
          this.capturer = null
        }
        await this.destroyCapturerInstance(localCapturer)
      }
      if (this.transitionEpoch === epoch) {
        const message = `启动录音失败: ${this.describeError(err)}`
        hilog.error(LOG_DOMAIN, LOG_TAG, '%{public}s', message)
        await this.teardownCapturer()
        await this.stopBackgroundTask()
        await this.resetCommunicationDevice()
        this.currentMode = 'idle'
        this.callbacks.onError(message)
      }
      return false
    }
  }

  private async teardownCapturer(): Promise<void> {
    this.capturing = false
    const existing = this.capturer
    this.capturer = null
    if (!existing) {
      return
    }
    await this.destroyCapturerInstance(existing)
  }

  async stop(): Promise<void> {
    this.transitionEpoch += 1
    await this.teardownCapturer()
    await this.stopBackgroundTask()
    await this.resetCommunicationDevice()
    this.currentMode = 'idle'
    if (!this.released) {
      this.refreshRouteInfo()
    }
  }

  async release(): Promise<void> {
    this.released = true
    await this.stop()
    if (this.routingManager && this.deviceChangeHandler) {
      try {
        this.routingManager.off('deviceChange', this.deviceChangeHandler)
      } catch {
        // Best-effort unsubscribe.
      }
      this.deviceChangeHandler = null
    }
  }
}
