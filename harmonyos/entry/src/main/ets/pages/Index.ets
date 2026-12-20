import { webview } from '@kit.ArkWeb'
import { common } from '@kit.AbilityKit'
import {
  LINX_ALLOW_MIXED_CONTENT,
  LINX_ALLOWED_HOSTS,
  LINX_PAPER_BG,
  LINX_SERVER_URL,
} from '../config/LinxConfig'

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
  @State private showingOffline: boolean = false
  @StorageLink('pendingDeepLinkUrl') @Watch('onPendingDeepLinkChange') pendingDeepLinkUrl: string = ''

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
    Column() {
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
    }
    .width('100%')
    .height('100%')
    .backgroundColor(LINX_PAPER_BG)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }
}
