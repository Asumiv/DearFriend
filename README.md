# DearFriend

一款面向 **Windows**、**macOS (Universal)** 与 **Android** 的极简、温润风格纯聊天 AI 客户端（基于 Flutter）。

- **纯粹聊天，无 Agent 能力**：只发送标准聊天补全消息（`system` / `user` / `assistant`），无工具调用、无多余干扰，专注自然有温度的对话。
- **用户自带 API（BYOK）**：支持任意 OpenAI 兼容接口（OpenAI、DeepSeek、OpenRouter、硅基流动及自定义中转站），支持拉取模型列表与一键测试连接。
- **拟人化聊天体验**：每个角色可独立开关「拟人化分段回复」（拆分为多条短气泡 + 模拟打字停顿 + 支持点击“立即显示”），也可切换为标准 SSE 流式输出。
- **人设与透明长期记忆**：自由创建多个朋友角色，按角色隔离长期记忆库和对话前情摘要，支持手动增删改开关，也支持一键提炼与按轮数后台静默整理。
- **多语言与明暗双主题**：支持简体中文、繁體中文、English 即时切换，以及暖纸浅色与炭黑暗色主题。
- **纯本地存储与跨端迁移**：数据全部保存在本机 SQLite 数据库，API Key 存于平台安全凭证库，支持一键导出/导入 JSON 备份（默认不导出 API Key，安全迁移）。

---

## 本地运行与打包

本机 Flutter SDK 已安装至 `C:\src\flutter`（建议将 `C:\src\flutter\bin` 加入系统环境变量 `PATH`）。

### 运行静态检查与单元测试
```powershell
C:\src\flutter\bin\flutter.bat analyze
C:\src\flutter\bin\flutter.bat test
```

### 运行 / 打包 Windows 桌面端
需要安装 **Visual Studio 2022（勾选“使用 C++ 的桌面开发”工作负载）**，然后执行：
```powershell
flutter run -d windows
flutter build windows --release
```
构建产物位于 `build/windows/x64/runner/Release/`（可执行文件 `DearFriend.exe`）。

### 运行 / 打包 macOS 桌面端（Universal：Apple Silicon + Intel）
需要在 macOS 上安装 **Xcode**（macOS 插件已全部通过 Swift Package Manager 管理，无需 CocoaPods），然后执行：
```bash
flutter run -d macos
flutter build macos --release
```
构建产物位于 `build/macos/Build/Products/Release/DearFriend.app`。
> 未经 Apple 公证的 `.dmg` 首次打开若触发系统提示，可在「访达 → 应用程序」中右键 `DearFriend.app` 选择「打开」，或执行 `xattr -cr /Applications/DearFriend.app`。

### 运行 / 打包 Android APK
需要安装 **Android Studio & Android SDK** 并完成 `flutter doctor --android-licenses`，然后执行：
```powershell
flutter run -d android
flutter build apk --release
```
构建产物位于 `build/app/outputs/flutter-apk/app-release.apk`。

> **云端手动打包**：仓库已内置 `.github/workflows/build.yml`（全平台发版）与 `.github/workflows/build-single.yml`（单平台打包，默认均不随 `git push` 自动触发）。需要打包时，前往 GitHub 仓库的 **Actions** 页面手动 **Run workflow**，产物直接输出：
> - Windows：`DearFriend-<版本号>-windows-x64-setup.exe`
> - macOS Universal：`DearFriend-<版本号>-macos-universal.dmg`
> - Android：`DearFriend-<版本号>-arm64-v8a.apk`、`armeabi-v7a.apk`、`x86_64.apk`
