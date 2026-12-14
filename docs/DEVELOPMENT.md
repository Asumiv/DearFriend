# 开发指南

面向人类开发者的环境搭建与开发流程说明。AI agent 用的代码约定见
[AGENTS.md](../AGENTS.md)。

---

## 环境搭建

### 1. Flutter SDK

需要 **Flutter 3.50.3 stable** 或更新版本（`pubspec.yaml` 要求 `sdk: ^3.14.3`，
对应 Dart 3.14.3）。

```bash
# 从 https://docs.flutter.dev/release/archive 下载对应平台的 stable 包
# 解压后把 flutter/bin 加入 PATH
flutter --version
```

> ⚠️ **SDK 不要放在含中文或空格的路径下。**
> Flutter 的 shader 编译器（`impellerc`）按 ANSI 处理路径，中文会被解成乱码，
> 导致 `flutter test` / `build` 报 `impellerc failure` 和
> `Included file not found: flutter/runtime_effect.glsl`。
>
> 项目本身的路径含中文没有问题，只有 SDK 的安装位置敏感。

### 2. Windows 桌面构建

需要 **Visual Studio 2022 Build Tools**，并在安装器里勾选：

- 「使用 C++ 的桌面开发」工作负载（VCTools）
- **「C++ ATL for latest v143 build tools」**（单独一项，容易漏）
- Windows 10/11 SDK

ATL 是 `flutter_secure_storage_windows` 的编译依赖，缺了会报：

```
error C1083: 无法打开包括文件: "atlstr.h"
```

装好后 `flutter doctor` 的 Visual Studio 一项应为 `[√]`。

### 3. Android 构建（可选）

需要 Android Studio + Android SDK，然后：

```bash
flutter doctor --android-licenses
flutter build apk --release
```

只做 Windows 桌面开发可以不装。

### 4. iOS 构建（可选，仅 macOS）

需要在 macOS 上安装 **Xcode**（支持 iOS 15.0+，插件已通过 Swift Package Manager 管理，无需 CocoaPods）：

```bash
flutter run -d ios
flutter build ios --release --no-codesign
```

如需签名安装到真机或归档分发，可在 Xcode 中打开 `ios/Runner.xcworkspace` 配置 Team 签名，或运行 `flutter build ipa`。

### 5. 拉依赖

```bash
flutter pub get
```

## 日常开发

```bash
flutter analyze                     # 静态检查，应为 0 issue
flutter test                        # 单元测试
flutter run -d windows              # 调试运行（支持热重载）
flutter build windows --debug       # 只编译不运行
```

调试版产物在 `build/windows/x64/runner/Debug/DearFriend.exe`。

### 测试被代理干扰？

如果 shell 里设了 `HTTP_PROXY`，`flutter test` 会报
`SocketException ... 127.0.0.1:<port>`——它自己的 test listener 走本地 WebSocket，
被代理截走了。临时关闭代理，或设置：

```powershell
$env:NO_PROXY="127.0.0.1,localhost,::1"     # PowerShell
export NO_PROXY="127.0.0.1,localhost,::1"   # bash
```

### 改了默认角色/欢迎语没生效？

种子数据只在数据库为空时写入（`LocalStore.seedDefaultsIfEmpty`）。
要看到新的默认角色，需要删掉旧数据库后重启：

| 平台 | 数据库位置 |
|---|---|
| Windows | `%APPDATA%\com.dearfriend\DearFriend\dear_friend.db` |
| Android | 应用私有目录下的 `dear_friend.db` |
| iOS | 应用沙盒 `Documents/dear_friend.db`（`sqflite` 默认数据库目录） |

> ⚠️ 这个库里有全部聊天记录、记忆和 API 配置（Key 本身在系统密钥库里，不在库内，
> 但配置记录会丢）。**删之前先复制一份备份。**

## 代码结构

```
lib/
├── main.dart                     应用入口
├── app/
│   ├── app_state.dart            全局状态（ChangeNotifier）
│   ├── app_l10n.dart             三语文案（简中/繁中/英）
│   └── theme.dart                主题、WarmPalette 配色、CladeMotion 时长
├── data/
│   ├── db/database_helper.dart   SQLite 建表与迁移
│   ├── models/                   数据模型（Persona / ChatMessage / MemoryItem /
│   │                             ContextSummaryChunk …）
│   └── repositories/
│       ├── local_store.dart      数据读写、备份导入导出
│       └── secret_store.dart     API Key 的平台密钥库封装
├── services/
│   ├── openai_chat_service.dart  OpenAI 兼容接口（SSE 流式 + 非流式）
│   ├── prompt_builder.dart       组装请求消息、按 token 预算裁剪历史
│   ├── token_estimator.dart      轻量 token 估算（中英混排）
│   ├── context_compressor.dart   把较早的对话压缩成摘要、摘要过多时归档合并
│   ├── memory_extractor.dart     长期记忆提炼
│   ├── desktop_window_service.dart  桌面端无边框窗口控制
│   └── pacing_engine.dart        「拟人化分段」的节奏控制
└── ui/
    ├── screens/                  对话、朋友、记忆、设置四个工作区
    └── widgets/                  Clade 设计系统组件
```

## 数据流

1. 用户在 `ChatComposer` 输入 → `AppState.sendMessage`
2. `PromptBuilder` 组装 system 提示（人设 + 记忆 + 前情摘要）+ 历史消息
3. `OpenAiChatService` 请求 API，流式或一次性返回
4. 回复落库（`LocalStore`），按 `humanizedPacing` 决定是否拆成多条气泡
5. 每 N 轮触发一次 `MemoryExtractor` 后台提炼记忆

## 云同步（OneDrive）构建配置

源码仓库中**不内置**明文的 Microsoft Entra ID Client ID。

- **GitHub Actions 官方发版**：在仓库的 `Settings → Secrets and variables → Actions` 新增名为 `ONEDRIVE_CLIENT_ID` 的 Secret，[build.yml](../.github/workflows/build.yml) 与 [build-single.yml](../.github/workflows/build-single.yml) 会在打包 Windows / macOS / Android / iOS 时自动通过 `--dart-define=ONEDRIVE_CLIENT_ID=...` 注入，普通用户下载安装包即可一键登录 OneDrive。
- **本地自编译**：构建或运行时传 `--dart-define=ONEDRIVE_CLIENT_ID=<你的ID>`，或直接在 App 设置页「云端同步 → OneDrive → 自定义 Client ID」中填写（也随时可改用无需任何账号注册的 WebDAV / NAS 同步）。

## 提交前检查

```bash
flutter analyze     # 必须 0 issue
flutter test        # 必须全过
```

## 已知限制

- 上下文压缩靠估算 token（`token_estimator.dart`，中英混排系数），不是真实分词，
  预算会略微偏保守
- 摘要质量取决于压缩所用模型，小模型下可能出现细节丢失
