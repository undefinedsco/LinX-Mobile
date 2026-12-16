import { copyFileSync, existsSync, readFileSync, writeFileSync } from 'node:fs'
import { execFileSync } from 'node:child_process'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { buildCapacitorConfig } from './config-model.mjs'

const __dirname = path.dirname(fileURLToPath(import.meta.url))
const repoRoot = path.resolve(__dirname, '..')

/**
 * Patches AndroidManifest.xml with:
 * - `linx://` custom URL scheme deep link (for `/device?code=...` & OAuth/QR flows)
 * - HTTPS App Link intent-filter for the configured hosted host
 * - Cleartext traffic ONLY when targeting an `http://` dev server URL
 */
export function patchAndroidManifestXml(xml, config) {
  let next = xml
  const hostedUrl = config.server?.url ? new URL(config.server.url) : null

  if (config.server?.cleartext && !next.includes('android:usesCleartextTraffic=')) {
    next = next.replace('<application', '<application\n        android:usesCleartextTraffic="true"')
  }

  if (!next.includes('android:scheme="linx"')) {
    const schemeFilter = [
      '            <intent-filter>',
      '                <action android:name="android.intent.action.VIEW" />',
      '                <category android:name="android.intent.category.DEFAULT" />',
      '                <category android:name="android.intent.category.BROWSABLE" />',
      '                <data android:scheme="linx" />',
      '            </intent-filter>',
    ]

    if (hostedUrl && hostedUrl.protocol === 'https:') {
      schemeFilter.push(
        '            <intent-filter>',
        '                <action android:name="android.intent.action.VIEW" />',
        '                <category android:name="android.intent.category.DEFAULT" />',
        '                <category android:name="android.intent.category.BROWSABLE" />',
        `                <data android:scheme="https" android:host="${hostedUrl.hostname}" android:pathPrefix="/device" />`,
        '            </intent-filter>',
      )
    }

    next = next.replace('</activity>', `${schemeFilter.join('\n')}\n        </activity>`)
  }

  return next
}

/**
 * Patches android/app/build.gradle so CI release builds can sign with
 * ANDROID_KEYSTORE_PATH / ANDROID_KEYSTORE_PASSWORD / ANDROID_KEY_ALIAS /
 * ANDROID_KEY_PASSWORD / ANDROID_KEYSTORE_TYPE and override versionCode / versionName.
 */
export function patchAndroidAppBuildGradle(gradle) {
  let next = gradle
  if (!next.includes('ANDROID_VERSION_CODE')) {
    next = next.replace(
      /versionCode\s+\d+/,
      'versionCode (System.getenv("ANDROID_VERSION_CODE")?.toInteger() ?: 1)',
    )
    next = next.replace(
      /versionName\s+"[^"]*"/,
      'versionName (System.getenv("ANDROID_VERSION_NAME") ?: "0.1.0")',
    )
  }

  if (!next.includes('ANDROID_KEYSTORE_PATH')) {
    const replacement = `    signingConfigs {
        release {
            def ksPath = System.getenv("ANDROID_KEYSTORE_PATH")
            if (ksPath) {
                storeFile file(ksPath)
                storePassword System.getenv("ANDROID_KEYSTORE_PASSWORD")
                keyAlias System.getenv("ANDROID_KEY_ALIAS")
                keyPassword System.getenv("ANDROID_KEY_PASSWORD")
                def ksType = System.getenv("ANDROID_KEYSTORE_TYPE")
                if (ksType) {
                    storeType ksType
                }
            }
        }
    }
    buildTypes {
        release {
            if (System.getenv("ANDROID_KEYSTORE_PATH")) {
                signingConfig signingConfigs.release
            }`
    next = next.replace(/    buildTypes \{\r?\n        release \{/, replacement)
  }

  return next
}

/**
 * Patches iOS Info.plist with:
 * - `linx://` custom URL scheme so QR/deep links route into `/device?code=...`
 * - `ITSAppUsesNonExemptEncryption = false` for unattended TestFlight uploads
 * - `CFBundleDisplayName = LinX`
 */
export function patchIosInfoPlist(plist, config = {}) {
  let next = plist
  const bundleId = config.appId || 'co.undefineds.linx'
  const appName = config.appName || 'LinX'

  if (!next.includes('<key>ITSAppUsesNonExemptEncryption</key>')) {
    const complianceBlock = [
      '\t<key>ITSAppUsesNonExemptEncryption</key>',
      '\t<false/>',
    ].join('\n')
    next = next.replace('</dict>\n</plist>', `${complianceBlock}\n</dict>\n</plist>`)
  }

  if (!next.includes('<key>CFBundleDisplayName</key>')) {
    const displayNameBlock = [
      '\t<key>CFBundleDisplayName</key>',
      `\t<string>${appName}</string>`,
    ].join('\n')
    next = next.replace('</dict>\n</plist>', `${displayNameBlock}\n</dict>\n</plist>`)
  }

  if (!next.includes('<string>linx</string>')) {
    const urlTypesBlock = [
      '\t<key>CFBundleURLTypes</key>',
      '\t<array>',
      '\t\t<dict>',
      '\t\t\t<key>CFBundleURLName</key>',
      `\t\t\t<string>${bundleId}</string>`,
      '\t\t\t<key>CFBundleURLSchemes</key>',
      '\t\t\t<array>',
      '\t\t\t\t<string>linx</string>',
      '\t\t\t</array>',
      '\t\t</dict>',
      '\t</array>',
    ].join('\n')
    next = next.replace('</dict>\n</plist>', `${urlTypesBlock}\n</dict>\n</plist>`)
  }

  return next
}

function runCap(args) {
  const capBin = path.join(repoRoot, 'node_modules', '.bin', process.platform === 'win32' ? 'cap.cmd' : 'cap')
  if (!existsSync(capBin)) {
    throw new Error(`Capacitor CLI not found at ${capBin}. Run "npm install" first.`)
  }
  execFileSync(capBin, args, { cwd: repoRoot, stdio: 'inherit' })
}

function applyAndroidBrandAssets(config) {
  const manifestPath = path.join(repoRoot, 'android', 'app', 'src', 'main', 'AndroidManifest.xml')
  if (existsSync(manifestPath)) {
    const raw = readFileSync(manifestPath, 'utf8')
    const patched = patchAndroidManifestXml(raw, config)
    if (patched !== raw) writeFileSync(manifestPath, patched, 'utf8')
  }

  const gradlePath = path.join(repoRoot, 'android', 'app', 'build.gradle')
  if (existsSync(gradlePath)) {
    const raw = readFileSync(gradlePath, 'utf8')
    const patched = patchAndroidAppBuildGradle(raw)
    if (patched !== raw) writeFileSync(gradlePath, patched, 'utf8')
  }

  const icon512 = path.join(repoRoot, 'assets', 'icon-512.png')
  const icon192 = path.join(repoRoot, 'assets', 'icon-192.png')
  const resRoot = path.join(repoRoot, 'android', 'app', 'src', 'main', 'res')
  if (existsSync(icon512) && existsSync(resRoot)) {
    const densities = [
      ['mipmap-mdpi', icon192],
      ['mipmap-hdpi', icon192],
      ['mipmap-xhdpi', icon192],
      ['mipmap-xxhdpi', icon512],
      ['mipmap-xxxhdpi', icon512],
    ]
    for (const [folder, sourceIcon] of densities) {
      const dir = path.join(resRoot, folder)
      if (!existsSync(dir)) continue
      for (const name of ['ic_launcher.png', 'ic_launcher_round.png', 'ic_launcher_foreground.png']) {
        const dest = path.join(dir, name)
        if (existsSync(dest)) copyFileSync(sourceIcon, dest)
      }
    }
  }

  const icBgPath = path.join(resRoot, 'values', 'ic_launcher_background.xml')
  if (existsSync(icBgPath)) {
    writeFileSync(
      icBgPath,
      '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n    <color name="ic_launcher_background">#F7F4ED</color>\n</resources>\n',
      'utf8',
    )
  }
}

function applyIosBrandAssets(config) {
  const plistPath = path.join(repoRoot, 'ios', 'App', 'App', 'Info.plist')
  if (existsSync(plistPath)) {
    const raw = readFileSync(plistPath, 'utf8')
    const patched = patchIosInfoPlist(raw, config)
    if (patched !== raw) writeFileSync(plistPath, patched, 'utf8')
  }

  const icon1024 = path.join(repoRoot, 'assets', 'icon-1024.png')
  const iconFallback = path.join(repoRoot, 'assets', 'icon-512.png')
  const iosIconSrc = existsSync(icon1024) ? icon1024 : iconFallback
  const iosIconDest = path.join(repoRoot, 'ios', 'App', 'App', 'Assets.xcassets', 'AppIcon.appiconset', 'AppIcon-512@2x.png')
  if (existsSync(iosIconSrc) && existsSync(path.dirname(iosIconDest))) {
    copyFileSync(iosIconSrc, iosIconDest)
  }
}

const isMain = process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)

if (isMain) {
  const platform = process.argv[2]
  if (platform !== 'android' && platform !== 'ios') {
    console.error('Usage: node scripts/sync-platform.mjs <android|ios>')
    process.exit(1)
  }

  const config = buildCapacitorConfig(process.env)
  writeFileSync(path.join(repoRoot, 'capacitor.config.json'), `${JSON.stringify(config, null, 2)}\n`, 'utf8')

  const platformDir = path.join(repoRoot, platform)
  if (!existsSync(platformDir)) {
    runCap(['add', platform])
  }
  runCap(['sync', platform])

  if (platform === 'android') {
    applyAndroidBrandAssets(config)
  } else {
    applyIosBrandAssets(config)
  }

  console.log(`[linx-mobile] ${platform} synced cleanly -> ${config.server?.url ?? config.webDir}`)
}
