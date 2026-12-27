import { webview } from '@kit.ArkWeb'
import { common } from '@kit.AbilityKit'
import {
  LINX_ALLOW_MIXED_CONTENT,
  LINX_ALLOWED_HOSTS,
  LINX_PAPER_BG,
  LINX_SERVER_URL,
} from '../config/LinxConfig'
import {
  VOICE_BRIDGE_METHODS,
  VOICE_BRIDGE_NAME,
  VoiceBridge,
  VoiceJsProxyObject,
} from '../voice/VoiceBridge'
import {
  formatVoiceModeLabel,
  formatVoiceRouteLabel,
  VoiceCaptureMode,
  VoiceStatusSnapshot,
} from '../voice/VoiceTypes'

function isAllowedHost(hostname: string): boolean {
  const lower = hostname.toLowerCase()
  for (const pattern of LINX_ALLOWED_HOSTS) {
    const normalized = pattern.toLowerCase()
    if (normalized.startsWith('*.')) {
      const suffix = normalized.slice(1)
      if (lower.endsWith(suffix) && lower.length > suffix.length) {
        return true
      }
    } else if (lower === normalized) {
      return true
    }
  }
  return false
}

function resolveDeepLinkTargetUrl(rawUri: string): string | null {
  const trimmed = rawUri.trim()
  if (!trimmed) return null

  if (trimmed.startsWith('linx://')) {
    const rest = trimmed.slice('linx://'.length)
    const pathPart = rest.startsWith('/') ? rest : `/${rest}`
    if (pathPart.startsWith('//') || pathPart.startsWith('/auth/callback')) {
      return null
    }
    return `${LINX_SERVER_URL}${pathPart}`
  }

  if (trimmed.startsWith('https://') || trimmed.startsWith('http://')) {
    const match = trimmed.match(/^https?:\/\/([^/?#]+)(\/[^#]*)?/)
    if (!match) return null
    const host = match[1]
    const pathAndQuery = match[2] || '/'
    if (!isAllowedHost(host) || pathAndQuery.startsWith('/auth/callback')) {
      return null
    }
    return trimmed
  }

  return null
}

@Entry
@Component
struct Index {
  private webController: webview.WebviewController = new webview.WebviewController()
  private voiceBridge: VoiceBridge | null = null
  private voiceProxy: VoiceJsProxyObject | null = null
  @State private showingOffline: boolean = false
  @State private voicePanelExpanded: boolean = false
  @State private voiceMode: VoiceCaptureMode = 'idle'
  @State private voiceCapturing: boolean = false
  @State private voiceSpeechActive: boolean = false
  @State private voicePlaying: boolean = false
  @State private voiceInputRouteLabel: string = '未就绪'
  @State private voiceOutputRouteLabel: string = '未就绪'
  @State private voicePermissionLabel: string = '未授权'
  @State private voiceLastError: string = ''
  @State private voiceLastTranscript: string = ''
  @State private pttHolding: boolean = false
  @StorageLink('pendingDeepLinkUrl') @Watch('onPendingDeepLinkChange') pendingDeepLinkUrl: string = ''

  aboutToAppear(): void {
    const context = getContext(this) as common.UIAbilityContext
    this.voiceBridge = new VoiceBridge(context, this.webController, (status: VoiceStatusSnapshot) => {
      this.applyVoiceStatus(status)
    })
    this.voiceProxy = this.voiceBridge.getProxyObject()
    this.applyVoiceStatus(this.voiceBridge.getSnapshot())
  }

  aboutToDisappear(): void {
    if (this.voiceBridge) {
      this.voiceBridge.release().catch(() => {})
      this.voiceBridge = null
    }
    this.voiceProxy = null
  }

  private applyVoiceStatus(status: VoiceStatusSnapshot): void {
    this.voiceMode = status.mode
    this.voiceCapturing = status.capturing
    this.voiceSpeechActive = status.speechActive
    this.voicePlaying = status.playing
    this.voiceInputRouteLabel = formatVoiceRouteLabel(status.inputRoute)
    this.voiceOutputRouteLabel = formatVoiceRouteLabel(status.outputRoute)
    if (status.permission === 'granted') {
      this.voicePermissionLabel = '麦克风已授权'
    } else if (status.permission === 'denied') {
      this.voicePermissionLabel = '麦克风被拒绝'
    } else {
      this.voicePermissionLabel = '麦克风未授权'
    }
    this.voiceLastError = status.lastError
    this.voiceLastTranscript = status.lastTranscript
  }

  private getVoicePillLabel(): string {
    if (this.voicePlaying) {
      return '播报中'
    }
    if (this.voiceMode === 'phone_mic_vad') {
      return this.voiceSpeechActive ? '收音中' : '手机麦'
    }
    if (this.voiceMode === 'earphone_continuous') {
      return this.voiceSpeechActive ? '耳机收音' : '耳机'
    }
    if (this.voiceMode === 'push_to_talk') {
      return this.pttHolding ? '松开发送' : '按住说话'
    }
    return '语音'
  }

  private getVoiceDotColor(): string {
    if (this.voicePlaying) {
      return '#2F6F8F'
    }
    if (this.voiceSpeechActive) {
      return '#C7523A'
    }
    if (this.voiceCapturing) {
      return '#2E7D5B'
    }
    return '#8A8177'
  }

  private selectVoiceMode(mode: VoiceCaptureMode): void {
    if (!this.voiceBridge) {
      return
    }
    this.voiceBridge.switchMode(mode).catch(() => {})
  }

  @Builder
  private buildVoiceModeOption(mode: VoiceCaptureMode) {
    Button(formatVoiceModeLabel(mode))
      .fontSize(12)
      .height(32)
      .width('100%')
      .fontColor(this.voiceMode === mode ? '#FFFFFF' : '#2B2621')
      .backgroundColor(this.voiceMode === mode ? '#2B2621' : '#EFE9DD')
      .borderRadius(8)
      .onClick(() => {
        this.selectVoiceMode(mode)
      })
  }

  @Builder
  private buildVoiceOverlay() {
    Column({ space: 8 }) {
      if (this.voicePanelExpanded) {
        Column({ space: 6 }) {
          Row() {
            Text('语音监听')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor('#2B2621')
            Blank()
            Text('收起')
              .fontSize(12)
              .fontColor('#6E655B')
              .onClick(() => {
                this.voicePanelExpanded = false
              })
          }
          .width('100%')

          this.buildVoiceModeOption('phone_mic_vad')
          this.buildVoiceModeOption('earphone_continuous')

          Button(this.pttHolding ? '松开结束说话' : '按住说话')
            .fontSize(12)
            .height(32)
            .width('100%')
            .fontColor(this.voiceMode === 'push_to_talk' ? '#FFFFFF' : '#2B2621')
            .backgroundColor(this.pttHolding ? '#C7523A' : (this.voiceMode === 'push_to_talk' ? '#2B2621' : '#EFE9DD'))
            .borderRadius(8)
            .onTouch((event: TouchEvent) => {
              if (!this.voiceBridge) {
                return
              }
              if (event.type === TouchType.Down) {
                this.pttHolding = true
                this.voiceBridge.beginPushToTalk()
              } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
                this.pttHolding = false
                this.voiceBridge.endPushToTalk()
              }
            })

          this.buildVoiceModeOption('idle')

          Text(`输入: ${this.voiceInputRouteLabel} · 输出: ${this.voiceOutputRouteLabel}`)
            .fontSize(10)
            .fontColor('#6E655B')
            .width('100%')
          Text(this.voicePermissionLabel)
            .fontSize(10)
            .fontColor('#6E655B')
            .width('100%')

          if (this.voiceLastError) {
            Text(this.voiceLastError)
              .fontSize(10)
              .fontColor('#B23A2B')
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
          } else if (this.voiceLastTranscript) {
            Text(this.voiceLastTranscript)
              .fontSize(10)
              .fontColor('#4A433B')
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
          }
        }
        .width(196)
        .padding(10)
        .backgroundColor('rgba(247, 244, 237, 0.96)')
        .border({ width: 1, color: '#D8D0C2' })
        .borderRadius(12)
        .shadow({ radius: 12, color: 'rgba(43, 38, 33, 0.14)', offsetY: 4 })
      }

      Row({ space: 6 }) {
        Row()
          .width(8)
          .height(8)
          .borderRadius(4)
          .backgroundColor(this.getVoiceDotColor())
        Text(this.getVoicePillLabel())
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor('#2B2621')
      }
      .height(32)
      .padding({ left: 10, right: 12 })
      .backgroundColor('rgba(247, 244, 237, 0.92)')
      .border({ width: 1, color: '#D8D0C2' })
      .borderRadius(16)
      .shadow({ radius: 8, color: 'rgba(43, 38, 33, 0.12)', offsetY: 2 })
      .onClick(() => {
        this.voicePanelExpanded = !this.voicePanelExpanded
      })
    }
    .alignItems(HorizontalAlign.End)
    .margin({ right: 14, bottom: 20 })
  }

  private resolveInitialUrl(): string {
    if (this.pendingDeepLinkUrl) {
      const resolved = resolveDeepLinkTargetUrl(this.pendingDeepLinkUrl)
      this.pendingDeepLinkUrl = ''
      if (resolved) return resolved
    }
    return LINX_SERVER_URL
  }

  private onPendingDeepLinkChange(): void {
    if (!this.pendingDeepLinkUrl) return
    const resolved = resolveDeepLinkTargetUrl(this.pendingDeepLinkUrl)
    this.pendingDeepLinkUrl = ''
    if (resolved) {
      this.showingOffline = false
      try {
        this.webController.loadUrl(resolved)
      } catch {
        // Ignore if controller is not yet attached; initial load will handle it.
      }
    }
  }

  private openExternalUrl(url: string): void {
    try {
      const context = getContext(this) as common.UIAbilityContext
      context.startAbility({
        action: 'ohos.want.action.viewData',
        entities: ['entity.system.browsable'],
        uri: url,
      })
    } catch {
      // Best-effort handoff to HarmonyOS system browser.
    }
  }

  onBackPress(): boolean {
    if (this.showingOffline) {
      this.showingOffline = false
      this.webController.loadUrl(LINX_SERVER_URL)
      return true
    }
    try {
      if (this.webController.accessBackward()) {
        this.webController.backward()
        return true
      }
    } catch {
      // Fall through to default system back behavior.
    }
    return false
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      Web({
        src: this.resolveInitialUrl(),
        controller: this.webController,
      })
        .width('100%')
        .height('100%')
        .backgroundColor(LINX_PAPER_BG)
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .databaseAccess(true)
        .onlineImageAccess(true)
        .fileAccess(false)
        .mixedMode(LINX_ALLOW_MIXED_CONTENT ? MixedMode.Compatible : MixedMode.None)
        .javaScriptProxy({
          object: this.voiceProxy as object,
          name: VOICE_BRIDGE_NAME,
          methodList: VOICE_BRIDGE_METHODS,
          controller: this.webController,
        })
        .onLoadIntercept((event) => {
          const url = event?.data?.getRequestUrl?.() ?? ''
          if (url.startsWith('linx-retry://')) {
            this.showingOffline = false
            this.webController.loadUrl(LINX_SERVER_URL)
            return true
          }
          if (!url || url.startsWith('resource://') || url.startsWith('about:') || url.startsWith('blob:') || url.startsWith('data:')) {
            return false
          }
          if (url.startsWith('linx://')) {
            const target = resolveDeepLinkTargetUrl(url)
            if (target) {
              this.webController.loadUrl(target)
            }
            return true
          }
          const hostMatch = url.match(/^https?:\/\/([^/?#:]+)/)
          if (hostMatch && !isAllowedHost(hostMatch[1])) {
            this.openExternalUrl(url)
            return true
          }
          return false
        })
        .onErrorReceive((event) => {
          const isMainFrame = event?.request?.isMainFrame?.() ?? false
          const errorCode = event?.error?.getErrorCode?.() ?? 0
          const requestUrl = event?.request?.getRequestUrl?.() ?? ''
          // ERR_ABORTED (-3) fires on normal OIDC / SPA redirects; never hijack with offline.html.
          if (!isMainFrame || errorCode === -3 || requestUrl.startsWith('resource://')) {
            return
          }
          this.showingOffline = true
          this.webController.loadUrl($rawfile('offline.html'))
        })
        .onPageEnd((event) => {
          const url = event?.url ?? ''
          if (url.startsWith('http://') || url.startsWith('https://')) {
            this.showingOffline = false
          }
        })

      this.buildVoiceOverlay()
    }
    .width('100%')
    .height('100%')
    .backgroundColor(LINX_PAPER_BG)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }
}
