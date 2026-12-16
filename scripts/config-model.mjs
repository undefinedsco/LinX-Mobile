export const DEFAULT_APP_ID = 'co.undefineds.linx'
export const DEFAULT_APP_NAME = 'LinX'
export const DEFAULT_HOSTED_URL = 'https://linx.undefineds.cn'

const DEFAULT_ALLOWED_NAVIGATION = [
  'linx.undefineds.cn',
  'linx.undefineds.co',
  'id.undefineds.co',
  '*.undefineds.co',
  '*.undefineds.cn',
  '*.sealosgzg.site',
]

/**
 * Normalizes a hosted URL and validates its scheme (`https:` or `http:` for LAN/dev).
 */
export function normalizeHostedUrl(rawUrl) {
  const candidate = (rawUrl ?? '').trim() || DEFAULT_HOSTED_URL
  let parsed
  try {
    parsed = new URL(candidate)
  } catch {
    throw new Error(`Invalid LINX_MOBILE_SERVER_URL: "${candidate}"`)
  }
  if (parsed.protocol !== 'https:' && parsed.protocol !== 'http:') {
    throw new Error(`LINX_MOBILE_SERVER_URL must use http or https, got "${parsed.protocol}"`)
  }
  return parsed.toString().replace(/\/+$/, '')
}

/**
 * Builds the Capacitor configuration object.
 *
 * Modes:
 * - `hosted` (default): loads live `https://linx.undefineds.cn` so every Web
 *   deployment upgrades the installed mobile app automatically without
 *   rebuilding native binaries, while preserving Solid OIDC callback origins.
 * - `local`: bundles `../web/dist` directly for offline-first / App Store OTA
 *   packaging without changing any app shell code.
 */
export function buildCapacitorConfig(env = {}) {
  const appId = (env.LINX_MOBILE_APP_ID ?? '').trim() || DEFAULT_APP_ID
  const appName = (env.LINX_MOBILE_APP_NAME ?? '').trim() || DEFAULT_APP_NAME
  const bundleMode = (env.LINX_MOBILE_BUNDLE_MODE ?? 'hosted').trim().toLowerCase() === 'local'
    ? 'local'
    : 'hosted'

  const basePlugins = {
    SplashScreen: {
      backgroundColor: '#F7F4ED',
      launchAutoHide: true,
      launchShowDuration: 600,
      showSpinner: false,
    },
    StatusBar: {
      style: 'LIGHT',
      backgroundColor: '#F7F4ED',
      overlaysWebView: false,
    },
    Keyboard: {
      resize: 'native',
      resizeOnFullScreen: true,
    },
  }

  if (bundleMode === 'local') {
    return {
      appId,
      appName,
      webDir: '../web/dist',
      server: {
        androidScheme: 'https',
        iosScheme: 'capacitor',
        allowNavigation: [...DEFAULT_ALLOWED_NAVIGATION],
      },
      android: {
        backgroundColor: '#F7F4ED',
        allowMixedContent: false,
      },
      ios: {
        backgroundColor: '#F7F4ED',
        contentInset: 'automatic',
      },
      plugins: basePlugins,
    }
  }

  const hostedUrl = normalizeHostedUrl(env.LINX_MOBILE_SERVER_URL)
  const parsed = new URL(hostedUrl)
  const cleartext = parsed.protocol === 'http:'
  const allowNavigation = Array.from(new Set([parsed.hostname, ...DEFAULT_ALLOWED_NAVIGATION]))

  return {
    appId,
    appName,
    webDir: 'www',
    server: {
      url: hostedUrl,
      cleartext,
      errorPath: 'offline.html',
      allowNavigation,
    },
    android: {
      backgroundColor: '#F7F4ED',
      allowMixedContent: cleartext,
    },
    ios: {
      backgroundColor: '#F7F4ED',
      contentInset: 'automatic',
    },
    plugins: basePlugins,
  }
}
