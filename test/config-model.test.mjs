import test from 'node:test'
import assert from 'node:assert/strict'
import { buildCapacitorConfig, DEFAULT_HOSTED_URL, normalizeHostedUrl } from '../scripts/config-model.mjs'
import { patchAndroidAppBuildGradle, patchAndroidManifestXml, patchIosInfoPlist } from '../scripts/sync-platform.mjs'

test('defaults to hosted https://linx.undefineds.cn with OIDC allowNavigation and offline fallback', () => {
  const config = buildCapacitorConfig({})
  assert.equal(config.appId, 'co.undefineds.linx')
  assert.equal(config.appName, 'LinX')
  assert.equal(config.webDir, 'www')
  assert.equal(config.server.url, DEFAULT_HOSTED_URL)
  assert.equal(config.server.cleartext, false)
  assert.equal(config.server.errorPath, 'offline.html')
  assert.ok(config.server.allowNavigation.includes('linx.undefineds.cn'))
  assert.ok(config.server.allowNavigation.includes('id.undefineds.co'))
  assert.ok(config.server.allowNavigation.includes('*.undefineds.co'))
  assert.equal(config.plugins.SplashScreen.backgroundColor, '#F7F4ED')
})

test('supports custom LAN http URL for local testing and enables cleartext only for http', () => {
  const config = buildCapacitorConfig({ LINX_MOBILE_SERVER_URL: 'http://192.168.1.20:5173/' })
  assert.equal(config.server.url, 'http://192.168.1.20:5173')
  assert.equal(config.server.cleartext, true)
  assert.equal(config.android.allowMixedContent, true)
  assert.ok(config.server.allowNavigation.includes('192.168.1.20'))
})

test('supports local bundle mode pointing to apps/web/dist for future App Store / OTA packaging', () => {
  const config = buildCapacitorConfig({ LINX_MOBILE_BUNDLE_MODE: 'local' })
  assert.equal(config.webDir, '../web/dist')
  assert.equal(config.server.url, undefined)
  assert.equal(config.server.androidScheme, 'https')
  assert.equal(config.server.iosScheme, 'capacitor')
})

test('rejects invalid hosted URLs', () => {
  assert.throws(() => normalizeHostedUrl('ftp://linx.undefineds.cn'), /must use http or https/)
  assert.throws(() => normalizeHostedUrl('not a url'), /Invalid LINX_MOBILE_SERVER_URL/)
})

test('patches AndroidManifest.xml with linx:// scheme and HTTPS /device App Link idempotently', () => {
  const sample = `<?xml version="1.0" encoding="utf-8"?>
<manifest>
    <application android:label="LinX">
        <activity android:name=".MainActivity">
        </activity>
    </application>
</manifest>`
  const config = buildCapacitorConfig({})
  const once = patchAndroidManifestXml(sample, config)
  assert.ok(once.includes('android:scheme="linx"'))
  assert.ok(once.includes('android:host="linx.undefineds.cn" android:pathPrefix="/device"'))
  assert.ok(!once.includes('usesCleartextTraffic'))
  assert.equal(patchAndroidManifestXml(once, config), once)

  const lanConfig = buildCapacitorConfig({ LINX_MOBILE_SERVER_URL: 'http://192.168.1.20:5173' })
  const lanPatched = patchAndroidManifestXml(sample, lanConfig)
  assert.ok(lanPatched.includes('android:usesCleartextTraffic="true"'))
})

test('patches iOS Info.plist with linx:// URL scheme idempotently', () => {
  const sample = `<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
\t<key>CFBundleName</key>
\t<string>LinX</string>
</dict>
</plist>`
  const once = patchIosInfoPlist(sample)
  assert.ok(once.includes('<key>CFBundleURLTypes</key>'))
  assert.ok(once.includes('<string>linx</string>'))
  assert.equal(patchIosInfoPlist(once), once)
})

test('patches android/app/build.gradle with release signing and env versioning idempotently', () => {
  const sample = `android {
    defaultConfig {
        versionCode 1
        versionName "1.0"
    }
    buildTypes {
        release {
            minifyEnabled false
        }
    }
}`
  const once = patchAndroidAppBuildGradle(sample)
  assert.ok(once.includes('ANDROID_VERSION_CODE'))
  assert.ok(once.includes('ANDROID_KEYSTORE_PATH'))
  assert.ok(once.includes('signingConfig signingConfigs.release'))
  assert.ok(once.indexOf('buildTypes {') < once.indexOf('signingConfig signingConfigs.release'))
  assert.equal(patchAndroidAppBuildGradle(once), once)
})
