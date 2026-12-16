# LinX Mobile

LinX 移动端薄壳独立仓库（Capacitor 7，覆盖 Android & iOS），默认直连线上 `https://linx.undefineds.cn`：

- **Web 升级即刻自动升级**：`LinX` Web 发布新版本后，手机端重新打开 App 自动生效，无需重装原生包。
- **Solid OIDC 原生兼容**：`allowNavigation` 放行 `linx.undefineds.cn`、`id.undefineds.co`、`*.undefineds.co`、`*.undefineds.cn`、`*.sealosgzg.site`，登录与回跳留在 App 内完成。
- **Web 侧零依赖原生桥**：配合 `LinX` 主仓 `apps/web/src/lib/pwa/capacitor-bridge.ts`，自动启用 Android 返回键、`linx://device?code=...` 深链跳转、状态栏浅/深色同步、高危右滑审批触觉反馈，并跳过浏览器 SW 缓存确保热更新零延迟。
- **旧 React Native 代码归档**：历史 RN/SwiftUI 实现已完整保留在分支 `archive/rn-legacy`。

## 本地开发 / 同步

```bash
npm ci
npm test

# 生成并同步 Android 工程（默认指向 https://linx.undefineds.cn）
npm run sync:android

# 指向自定义测试地址（如局域网或 RC）：
LINX_MOBILE_SERVER_URL=https://linx.sealosgzg.site npm run sync:android

# 生成并同步 iOS 工程（需 macOS + Xcode）
npm run sync:ios
```

## 云端自动构建 Android APK

每次 push 到 `main` 或手动触发 **Android APK (Capacitor)** workflow，都会自动构建并上传：
- `LinX-android-debug.apk`（随时可直接安装测试）
- `LinX-android-release.apk`（自动使用仓库已配置的 Keystore 签名；手动触发时勾选 `upload_pgyer` 可直发蒲公英扫码安装）

## 关于华为纯血鸿蒙（HarmonyOS NEXT）

纯血鸿蒙非 Android 架构，Capacitor 不直接支持；当前华为鸿蒙手机可通过浏览器「添加到桌面」使用同一套 `linx-web` PWA，后续如需华为 Push Kit 系统推送，可在本仓新增独立的 `harmony/`（ArkWeb 薄壳加载同一套 `https://linx.undefineds.cn`）。
