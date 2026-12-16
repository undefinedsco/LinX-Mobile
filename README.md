# LinX Mobile

LinX 三端移动端薄壳独立仓库（Android & iOS 基于 Capacitor 7；HarmonyOS NEXT 基于 ArkWeb），默认统一直连线上 `https://linx.undefineds.cn`：

- **Web 升级即刻自动升级**：`LinX` Web 发布新版本后，三端 App 重新打开自动生效，无需重装原生包。
- **Solid OIDC 原生兼容**：放行 `linx.undefineds.cn`、`id.undefineds.co`、`*.undefineds.co`、`*.undefineds.cn`、`*.sealosgzg.site`，登录与回跳留在 App 内完成。
- **Web 侧零依赖原生桥**：配合 `LinX` 主仓 `apps/web/src/lib/pwa/capacitor-bridge.ts`，自动启用返回键、`linx://device?code=...` 深链跳转、状态栏浅/深色同步、高危右滑审批触觉反馈，并跳过浏览器 SW 缓存确保热更新零延迟。
- **旧 React Native / SwiftUI 代码归档**：历史代码已完整保留在分支 `archive/rn-legacy`。

## 三端支持矩阵

| 平台 | 运行载体 | 自动热更新 | 流水线 | 验收方式 |
| --- | --- | --- | --- | --- |
| **Android / HarmonyOS 4.x** | Capacitor 7 APK (`co.undefineds.linx`) | ✅ | `.github/workflows/android-apk.yml` | 蒲公英扫码安装或 `adb install` |
| **iOS** | Capacitor 7 IPA (`co.undefineds.linx.apple`) | ✅ | `.github/workflows/ios-ipa.yml` | 手动/tag 触发 `macos-15` 编译并直传 TestFlight |
| **HarmonyOS NEXT (5.0+)** | 华为浏览器 ArkWeb PWA **+** 原生 `harmonyos/` ArkWeb 薄壳 (`co.undefineds.linx`) | ✅ | `.github/workflows/harmonyos-hap.yml` | 浏览器打开 `https://linx.undefineds.cn`「添加到桌面」即刻可用；或用 DevEco Studio 5.0+ 打开 `harmonyos/` 真机签名运行 |

## 本地开发 / 同步

```bash
npm ci
npm test

# Android（默认指向 https://linx.undefineds.cn）
npm run sync:android

# 指向自定义测试地址（如局域网或 RC）：
LINX_MOBILE_SERVER_URL=https://linx.sealosgzg.site npm run sync:android

# iOS（需 macOS + Xcode）
LINX_MOBILE_APP_ID=co.undefineds.linx.apple npm run sync:ios

# HarmonyOS NEXT（同步 LinxConfig.ets、app.json5、module.json5、图标与离线页）
npm run sync:harmonyos
```

## 云端构建流水线

1. **Android APK (`android-apk.yml`)**：每次 push 到 `main` 或手动触发，自动构建并上传 `LinX-android-debug.apk` 与 Keystore 签名的 `LinX-android-release.apk`；手动触发勾选 `upload_pgyer=true` 自动发布蒲公英扫码安装页。
2. **iOS & TestFlight (`ios-ipa.yml`)**：手动触发或推送 `ios-v*` tag，在 `macos-15` 上执行 Capacitor iOS 同步与模拟器编译门禁；勾选 `upload_testflight=true`（或打 `ios-v*` tag）时自动使用仓库已配置的 `ASC_KEY_ID` / `ASC_ISSUER_ID` / `ASC_PRIVATE_KEY_P8_BASE64` 进行云端签名归档并上传 TestFlight（App ID `6769953951`）。
3. **HarmonyOS NEXT (`harmonyos-hap.yml`)**：校验并同步 `harmonyos/`（Stage Model API 12+ ArkWeb 工程，内置 `linx://` 与 `https://linx.undefineds.cn/device` 深链、手势返回与离线兜底页），产出 `LinX-harmonyos-next-project.tar.gz`，在 DevEco Studio 5.0+ 打开并配置华为自动签名即可一键装入鸿蒙 NEXT 真机。
