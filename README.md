# DearFriend

一款面向 **Windows 桌面端** 与 **Android** 的极简、温润风格纯聊天 AI 客户端（基于 Flutter）。

- **纯粹聊天，无 Agent 能力**：只发送标准聊天补全消息（`system` / `user` / `assistant`），无工具调用、无多余干扰，专注自然有温度的对话。
- **用户自带 API（BYOK）**：支持任意 OpenAI 兼容接口（OpenAI、DeepSeek、OpenRouter、硅基流动及自定义中转站），支持拉取模型列表与一键测试连接。
- **拟人化聊天体验**：每个角色可独立开关「拟人化分段回复」（拆分为多条短气泡 + 模拟打字停顿 + 支持点击“立即显示”），也可切换为标准 SSE 流式输出。
- **人设与透明长期记忆**：自由创建多个朋友角色，按角色隔离长期记忆库和对话前情摘要，支持手动增删改开关，也支持一键提炼与按轮数后台静默整理。
- **纯本地存储与跨端迁移**：数据全部保存在本机 SQLite 数据库，支持一键导出/导入 JSON 备份（默认不导出 API Key，安全迁移）。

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

### 运行 / 打包 Android APK
需要安装 **Android Studio & Android SDK** 并完成 `flutter doctor --android-licenses`，然后执行：
```powershell
flutter run -d android
flutter build apk --release
```
构建产物位于 `build/app/outputs/flutter-apk/app-release.apk`。

> **云端手动打包**：仓库已内置 `.github/workflows/build.yml`（默认不会随 `git push` 自动触发）。需要打包时，前往 GitHub 仓库的 **Actions** 页面，点击 **Build Windows & Android** → **Run workflow**，构建完成后会自动附带中文更新日志并发布到仓库的 **Releases** 页面，可直接下载 `DearFriend-<版本号>-windows-x64-setup.exe` 以及 Android 的 `arm64-v8a`、`armeabi-v7a`、`x86_64` 三个独立 APK 文件（无需解压）。
