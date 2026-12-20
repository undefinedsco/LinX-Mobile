import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit'
import { hilog } from '@kit.PerformanceAnalysisKit'
import { window } from '@kit.ArkUI'
import { LINX_PAPER_BG } from '../config/LinxConfig'

const LOG_DOMAIN = 0x0000
const LOG_TAG = 'LinXEntryAbility'

export default class EntryAbility extends UIAbility {
  private captureDeepLink(want: Want): void {
    const uri = typeof want?.uri === 'string' ? want.uri.trim() : ''
    if (uri) {
      AppStorage.setOrCreate('pendingDeepLinkUrl', uri)
      hilog.info(LOG_DOMAIN, LOG_TAG, 'Captured deep link URI: %{public}s', uri)
    }
  }

  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    this.captureDeepLink(want)
  }

  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    this.captureDeepLink(want)
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(LOG_DOMAIN, LOG_TAG, 'Failed to load Index page: %{public}s', JSON.stringify(err))
        return
      }
      windowStage.getMainWindow((winErr, win) => {
        if (winErr || !win) return
        try {
          win.setWindowBackgroundColor(LINX_PAPER_BG)
          win.setWindowSystemBarProperties({
            statusBarColor: LINX_PAPER_BG,
            statusBarContentColor: '#2B2621',
            navigationBarColor: LINX_PAPER_BG,
            navigationBarContentColor: '#2B2621',
          })
        } catch (barErr) {
          hilog.warn(LOG_DOMAIN, LOG_TAG, 'System bar styling skipped: %{public}s', JSON.stringify(barErr))
        }
      })
    })
  }
}
