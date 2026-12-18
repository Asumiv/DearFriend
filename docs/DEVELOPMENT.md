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
> 导致 `dart tool/run_checks.dart` / `build` 报 `impellerc failure` 和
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
dart tool/run_checks.dart           # 全量测试
flutter run -d windows              # 调试运行（支持热重载）
flutter build windows --debug       # 只编译不运行
```

测试按功能放在 `checks/` 下。运行脚本会递归收集所有 Dart 文件，每个文件都要有
`main()` 入口。只跑单个文件可用 `flutter test checks/chat/chat_drafts.dart`。

调试版产物在 `build/windows/x64/runner/Debug/DearFriend.exe`。

### 测试被代理干扰？

如果 shell 里设了 `HTTP_PROXY`，`dart tool/run_checks.dart` 会报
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

## Apple 构建（Intel runner）

在 [单平台打包](../.github/workflows/build-single.yml) 中选择 macOS 或 iOS。此工作流仅上传构建产物，不会发版。[全平台发版](../.github/workflows/build.yml) 使用相同的 Apple 构建步骤。

- macOS 和 iOS 均直接在 `macos-26-intel` 运行，不尝试 ARM runner，也不自动换机重试。构建机是 Intel，产物架构不变：macOS Universal 支持 x86_64 和 arm64；iOS 未签名 IPA 为 arm64。
- Flutter SDK 和 Pub 依赖在 Intel 上分别复用缓存；构建、分析和测试不重复执行 Pub。产物上传后由同一个构建任务验证，发版仍要求两个 Apple 产物和其他平台及测试均通过。
- 可选实验：设置仓库 Actions **变量** `APPLE_INTEL_COMPILER_CACHE=true` 启用 Xcode 原生编译缓存（默认关闭）。缓存与 Intel 工具链及构建依赖绑定，仅保存不超过 256 MiB 的独立编译数据，不缓存 DerivedData、App 或签名文件。评估时应对比同一提交的 Intel 冷、热构建，分别记录队列、依赖准备、编译与缓存传输耗时。

## 提交前检查

```bash
flutter analyze     # 必须 0 issue
dart tool/run_checks.dart        # 必须全过
```

## 已知限制

- 上下文压缩靠估算 token（`token_estimator.dart`，中英混排系数），不是真实分词，
  预算会略微偏保守
- 摘要质量取决于压缩所用模型，小模型下可能出现细节丢失

### 上下文预算、记忆提炼和接口地址

- 上下文预算支持 `0`（不限）和 `1–2,000,000`。有限预算会给输出预留至多约三分之一，界面显示的是扣除预留后的输入预算；它仍是估算值。历史从最旧的轮次开始裁剪，必要上下文（系统提示与当前用户轮次）放不下时不会请求模型，请提高 API 设置里的预算后重试。
- 记忆提炼只载入最近 24 个有效说话轮次。分页按 `created_at, rowid` 查找，跳过错误和空消息，合并跨页的连续同角色气泡，图片仍保留文字占位；普通聊天和备份读取不变。
- API 优先使用 HTTPS。明文 HTTP 只允许本机回环地址，或经过明确确认的局域网 IP（RFC 1918 / IPv6 ULA）。信任仅对该设备、接口配置和确切地址有效，不随备份或同步导出。公网地址及非本机域名的 HTTP 会被阻止。拉取模型、测试连接和聊天共用此规则；模型请求不跟随 HTTP 重定向，请填写最终地址。
- `Flutter checks` 在 Pull Request 和向 `main` 推送时运行 `flutter analyze`、`dart tool/run_checks.dart`。打包工作流仍手动触发；更新第三方 Action 时先核对上游版本对应的提交 SHA。

本次参考测量（Windows、Flutter 3.50.3、测试模式、内存 SQLite）：同一位朋友有 10,000 条合成气泡，每 3 条切换角色，含图片、错误、空文本及相同时间戳。预热后交替读取 11 次取中位数，全量读取返回 10,000 条，耗时 16.02 ms；分页读取 24 个完整轮次返回 66 条有效气泡，耗时 1.04 ms。此结果仅测本地查询及模型对象构造，不代表冷启动、真实设备磁盘或大模型请求速度。

### 事件跟进与主动关心

本机事件识别、逐条同意、联系时段、SQLite v11 迁移以及验证命令见[事件跟进说明](EVENT_FOLLOWUPS.md)。

### 长期记忆 2.0

- 记忆分为核心、重要、普通和临时。核心与固定条目优先，重要条目不会因时间流逝归档；普通条目在话题相关时引用。临时条目可以填写到期日；对明天、今天等相对日期，提炼时以原消息的时间计算。未注明期限的默认七天，到期后移入「已归档」而不删除。
- 聊天前按当前用户消息在本地检索关键词及短中日文词组，再加上分类、时间和级别权重。不使用向量或额外服务。记忆最多占约 1,024 个估算 token（有限窗还受四分之一输入预算约束），候选挤不进预算就不发送，当前用户消息不会让位。记忆和摘要只作为单独的历史数据发送，不放进系统指令。
- 自动提炼与历史压缩只提取能指向本轮输入里真实用户原文的条目。查看原文时再次按角色、消息 ID、时间和引文核对；旧记忆不补造来源，删除或改写原消息后显示不可用。编辑事实不会把旧引文冒充新内容的来源。最近引用表示该条目随已接受的模型请求发送过，不代表模型一定在回答里用了它。
- 冲突建议确认前不进入长期记忆检索。接受后原条目归档，拒绝则保留原条目。新证据可再次提出已归档的事实。SQLite v9 只加列，备份和云同步仍兼容旧格式；较旧的导入不会抹去新的元数据，使用时间不会覆盖另一台设备的真实编辑。

### 聊天消息管理

- 桌面右键、移动端长按可引用、收藏、保存文字/图片消息的笔记为长期记忆、调整模型上下文、置顶、编辑与删除，也可多选、导出。收藏与置顶可从聊天页菜单找回。引用只保存消息 ID；消息不可用时不把缓存原文送给模型。
- 排除只控制当前版本的后续模型请求，不删本地聊天记录，也不能撤回已发给服务商的请求。被排除消息的原文、图片、引用及有直接来源的记忆不会出现在请求中；旧摘要保留在本地，但需重新从安全上下文生成。备份仍保留被排除内容。
- 历史重新生成以目标回复之前的记录生成一个独立备选，默认不进模型上下文。分支创建独立的会话副本并复制可用图片，原会话不变化。长图在本地渲染，最多 12,000 像素高；超过限制时可缩小选区再导出。

### 聊天工作区与 AppState 的职责

- `AppState` 仍是 Provider 暴露的同一个 ChangeNotifier，保留原公开方法、依赖注入、启动和释放顺序；它协调跨好友载入、聊天/记忆快照、通知和同步。切片通过同一 Dart library 的私有接口使用必要共享数据，并非新增多个 Provider。
- `chat_state.dart` 管聊天消息、生成、节奏和合并等待；`_ChatRuntime` 拥有生成令牌、按好友的上下文版本和取消资源，`_StreamingReplyBuffer` 单独拥有流式文本通知器和节流定时器。
- `draft_state.dart` 的会话对象负责按好友保管当前草稿、版本、切换代次和发送占用检查。持久化仍在草稿仓库，用户消息与草稿删除仍在同一事务，不由 UI 自行清空。
- `persona_state.dart` 管好友名册及切换流程；`provider_state.dart` 的路由对象负责好友指定、默认和压缩接口的优先级；`settings_state.dart` 拥有偏好默认值、恢复和持久化流程。
- `memory_state.dart` 按好友跟踪提炼和压缩，负责编排原有上下文限制，也拥有用同一历史快照和分钟键计算的预览缓存。`care_state.dart` 管本机关怀和定时循环。IM、云同步和版本检查分别放在单独切片。
- `HomeScreen` 负责工作区导航、快捷键和更新提示。聊天面板拥有引用和选择状态；派发挂起的草稿时必须实时检查聊天标签是否仍在前台，不可捕获旧的页面可见性。消息列表、好友列表、侧栏、导航与标签缓存分别位于 `lib/ui/screens/home/`。
