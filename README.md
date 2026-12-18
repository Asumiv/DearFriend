<div align="center">

<img src="docs/images/logo.png" width="140" alt="DearFriend Logo" />

# DearFriend

**一款极简、温润风格的纯聊天 AI 伴侣客户端**

支持 **Windows** · **macOS (Apple Silicon & Intel)** · **Android** · **iOS (15.0+)**

多协议 BYOK · 双向拟人节奏 · 图片视觉对话 · 透明长期记忆 · 外部 IM 通道 · E2EE 多端云同步

[下载安装](#一下载与安装) · [三步快速上手](#二三步快速上手) · [功能使用指南](#三功能使用指南) · [快捷键](#四快捷键与小技巧) · [常见问题](#六常见问题) · [源码构建](#七开发者指南本地运行与打包)

**简体中文** · [English](README.en.md)

</div>

---

## 界面预览

### 对话工作区
安静纯粹的聊天画布，左侧切换朋友与查看当前接口，输入框支持随时开关「拟人分段」、发送/粘贴图片，右上角直达当前朋友的记忆库、上下文压缩与人设编辑。

![对话界面预览](docs/images/preview-chat.jpg)

### 记忆与上下文压缩
每位朋友的长期记忆与上下文完全隔离、公开透明：支持按时间段自动或手动压缩超长对话为可编辑的剧情摘要片段，查看并润色对话前情摘要，以及按偏好、经历、关系、约定等分类管理或提炼条目录式记忆。

![记忆工作区预览](docs/images/preview-memory.jpg)

### 设置与接口配置
在一个页面内完成 OpenAI / Anthropic / Gemini 多协议接口管理、外部 IM 通道绑定、暖纸浅色 / 炭黑暗色主题与三语切换、对话节奏与记忆整理、OneDrive / WebDAV 端到端加密云同步及版本更新检查。

![设置界面预览](docs/images/preview-settings.jpg)

---

## 核心特性

- **纯粹陪伴，温润流畅**：聚焦自然有温度的对话体验，支持图片分享与视觉理解；页签懒加载保活、流式局部刷新与 SQLite WAL 加速，切换与长记录浏览都丝滑流畅。
- **多协议自带 API（BYOK）**：原生支持 **OpenAI 兼容**、**Anthropic Claude（Messages API）** 与 **Google Gemini** 三大协议，内置 **OpenAI、Anthropic、Gemini、DeepSeek、OpenRouter、硅基流动** 预设及自定义中转站，一键拉取模型列表与测试连接。
- **双向拟人节奏 & 流式双模式**：开启「拟人分段」后 AI 会像真人一样分多条短气泡回复并模拟打字节奏；搭配「连发消息合并」，你连续发出多条短消息会自动在停顿后合并为一轮回复，也可一键切换标准逐字流式输出。
- **透明长期记忆 & 上下文分段压缩**：每位朋友的对话记录、前情摘要与条目录式记忆彼此隔离，全部可查看、编辑、开关或删改；超长对话自动分段压缩为可编辑的剧情摘要片段，并可为后台压缩与记忆提炼单独指定快速小模型。
- **轻柔的主动关心 & 外部 IM 通道**：支持本地定时主动问候（遵守全局免打扰与不连发打扰原则，结合「约定」记忆发起自然寒暄）；还可为角色绑定 **QQ 官方机器人 / OneBot v11 / 微信 ClawBot**，私聊与软件内主历史及长期记忆实时合流。
- **多端云同步（可选 E2EE）与本地优先**：数据始终优先保存在本机 SQLite 与系统原生安全密钥库，既支持本地 JSON 备份迁移，也支持自选 **OneDrive（AppFolder）** 或 **WebDAV（坚果云 / Nextcloud / Alist / 自建 NAS）** 跨设备同步聊天记录、图片与自定义头像，可选 **AES-256-GCM 端到端加密** 与最近 5 版云端回滚。
- **多语言、双主题与桌面端常驻**：支持 **简体中文 / 繁體中文 / English** 与 **暖纸浅色 / 炭黑暗色 / 跟随系统** 同步切换；桌面端支持无边框窗口记忆位置、最小化到系统托盘、单实例保护及自动检查更新。

---

## 一、下载与安装

前往项目的 [GitHub Releases 页面](https://github.com/Asumiv/DearFriend/releases) 下载对应系统的安装包：

| 平台 | 下载文件 | 安装说明 |
| :--- | :--- | :--- |
| **Windows** | `DearFriend-<版本>-windows-x64-setup.exe`<br>`DearFriend-<版本>-windows-x64.zip` | 安装程序双击按提示完成安装；便携版解压后直接运行 `DearFriend.exe` |
| **macOS** | `DearFriend-<版本>-macos-universal.dmg` | 同时支持 Apple Silicon (M 系列) 与 Intel 芯片，打开 DMG 将 `DearFriend.app` 拖入「应用程序」 |
| **Android** | `DearFriend-<版本>-arm64-v8a.apk` | 绝大多数现代安卓手机直接安装 `arm64-v8a` 版本（老旧 32 位机型选 `armeabi-v7a`，模拟器选 `x86_64`） |
| **iOS** | `DearFriend-<版本>-ios-unsigned.ipa` | 未签名 IPA（需 iOS 15.0+），可通过 AltStore、SideStore、TrollStore 或 Xcode 自签安装 |

> **macOS 首次打开提示说明**：由于应用未经过 Apple 公证，首次打开若系统提示无法验证开发者，请在「访达 → 应用程序」中 **右键点击 `DearFriend.app` → 选择「打开」**；或者在终端执行一次：
> ```bash
> xattr -cr /Applications/DearFriend.app
> ```

---

## 二、三步快速上手

DearFriend 采用自带接口（BYOK）模式，软件本身不绑定任何官方账号或订阅，按下面三步配置好自己的 API 即可开始聊天：

### 第 1 步：配置你的 API 接口
1. 打开 DearFriend，点击顶部导航栏的 **「设置」**。
2. 在 **API 接口配置** 区域点击 **「+ 添加接口」**（或点击虚线框 **「新增接口」**）。
3. 填写接口信息：
   - **协议与快捷预设**：支持 **OpenAI 兼容 / Anthropic / Google Gemini** 三种协议；首次添加可直接点击顶部的 `OpenAI`、`Anthropic`、`Gemini`、`DeepSeek`、`OpenRouter` 或 `SiliconFlow` 预设自动填入地址和推荐模型。
   - **自定义中转站**：在 `Base URL` 中填入服务商提供的地址即可（支持标准 `https://` 或本地调试 `http://`，路径会自动规范化补全）。
   - **填写 API Key**：粘贴你的密钥（可点击右侧眼睛图标核对）。
   - **选择模型**：点击输入框右侧的 **「拉取模型」** 自动获取可用模型列表并从下拉框选择，也可以直接手动输入模型 ID。
4. 点击左下角 **「测试连接」** 确认返回成功，最后点击 **「保存配置」**。

> 小贴士：你可以添加多个 API 接口，点击某张接口卡片即可将其设为全局**默认**接口；也可以在朋友编辑页为不同朋友分别指定专属主模型，或在「对话与记忆」里为后台压缩与记忆提炼单独指定快速小模型。

### 第 2 步：选择或创建一位朋友
- 软件初次打开已内置两位开箱即聊的默认朋友（嘴硬心软的蓝色小鲸鱼娘 **大肥鱼**、脑洞很大的聊天搭子 **苏夏**），在左侧列表点击即可开聊。
- 如果你想打造专属聊天对象，点击顶部 **「朋友」** → **「+ 创建新朋友」**，可以自由定制：
  - **头像与基本信息**：上传本地图片作为头像，或选择 Emoji + 暖色底板，填写姓名与一句话简介。
  - **对你的称呼与开场白**：设定对方平时怎么称呼你，以及初次见面或清空对话后的第一句话。
  - **性格人设（System Prompt）**：用自然语言描述对方的性格、说话风格、背景故事或相处方式。
  - **绑定接口、回复节奏与主动关心**：可单独绑定某个 API 接口，开关「拟人分段」，设置主动关心静默间隔，或快捷绑定外部 IM 通道。

### 第 3 步：开始对话
切回顶部的 **「对话」** 页面，在底部输入框打字（或选图 / 粘贴图片）发送即可开始聊天。手机端可通过左上角菜单按钮滑出侧边栏切换朋友。

---

## 三、功能使用指南

### 1. 对话：更像真人的双向陪伴体验
- **切换回复节奏（拟人分段 vs 流式输出）**：
  - 点击输入框左下角的 **「拟人分段」** 按钮可随时开关。
  - **开启时**：日常聊天每轮随机回复 1～4 句，逐句发送并模拟打字停顿。长文、代码和列表保持完整。点击输入提示旁的 **「立即显示」** 即可马上展开剩余气泡。
  - **关闭时**：以标准流式逐字输出单条完整回复，支持随时中断生成。
- **连发消息合并**：在 **设置 → 对话与记忆** 中默认开启（默认停顿 1.5 秒，支持 0.5～6.0 秒微调）。你连续发几条短句时，消息会先逐条上屏，停顿片刻后合并为一轮发给模型；继续打字自动顺延等待，也可随时点击提示条右侧 **「立即回复」**。
- **图片分享与多模态视觉对话**：点击输入框左侧图片按钮最多一次发送 4 张图片（JPG / PNG / WebP / GIF），Windows / macOS 也支持直接 `Ctrl+V` / `⌘+V` 或右键粘贴截屏与剪贴板图片；大图自动本地缩放存储，气泡支持自适应网格与全屏缩放灯箱，较早轮次的历史图自动降级为占位符以节省 Token。
- **单条消息操作**：桌面端将鼠标悬停在气泡上，手机端长按气泡，即可 **复制内容**、**重新生成回复**（仅最新一条 AI 回复）或 **删除单条消息**。
- **顶部快捷工具**：对话区右上角显示当前朋友的 **上下文用量与压缩入口**、**记忆条数**（点击直达记忆库）、**编辑人设** 按钮，以及 **更多菜单**（可触发一次主动问候或清空当前对话）。

### 2. 记忆与上下文分段压缩
在顶部进入 **「记忆」** 工作区，可以看到当前朋友记住的所有内容，完全公开透明、由你掌控：
- **分段压缩记录**：长对话超出上下文预算时，系统会自动将较早的若干轮对话压缩为按时间段保存的剧情摘要片段（本机原始聊天记录始终完整保留），支持随时手动触发压缩、点开编辑摘要或重置压缩状态。
- **对话前情摘要**：概括你们近期聊过的背景脉络，支持点击手动修改或润色。
- **条目录式长期记忆**：按 **偏好**、**经历**、**关系**、**约定**、**其他** 五类归档，支持按分类筛选。你可以随时手动新增 / 编辑 / 删除、单独开关某条记忆，或点击 **「提炼最近对话」** 立刻总结新记忆。
- **自动后台静默整理**：前往 **设置 → 对话与记忆**，可开启自动整理并设置触发轮数，也可单独指定后台压缩与记忆提炼使用的快速小模型。

### 3. 主动关心与外部 IM 通道
- **轻柔的主动关心**：在 **设置 → 对话与记忆** 中配置全局免打扰时段（默认 `23:00 — 08:00`），在各角色编辑页可按朋友独立开关并设置静默间隔（4 小时～3 天）或点击试发。所有调度 100% 在本地运行，严格遵循「对方回复前绝不重复打扰」原则，结合「约定」记忆生成自然问候，并通过桌面系统通知、侧栏未读红点或已绑定的外部 IM 通道送达。
- **外部 IM 通道（QQ 官方 / OneBot v11 / 微信 ClawBot）**：前往 **设置 → 外部消息通道** 为角色绑定外部平台：
  - 支持 **QQ 官方机器人** 原生 WebSocket 直连、**OneBot v11**（如 NapCatQQ，支持收图转发给视觉模型与空白名单保护）以及 **微信 ClawBot**（内置二维码扫码授权、iLink 长轮询与「对方正在输入…」联动）。
  - 外部私聊与软件内主对话记录及长期记忆实时合流，内置拟人分段限速与连续失败自动停用保护，凭据隔离存于系统安全密钥库。
  - **QQ 群成员记忆**。开启「允许群内 @ 触发」后，QQ 官方机器人和 OneBot 按角色、通道、群和成员分别读取近期对话与长期记忆。群聊不使用私聊昵称和摘要。到「记忆」页选择群成员，即可单独查看、添加或提炼记忆。选择全部对话时，提炼会按成员分别请求模型。旧消息没有成员标识，保留原样。备份与同步会包含群和成员标识。

### 4. 设置：外观、云同步、本地备份与桌面常驻
- **模型高级参数**：在编辑 API 接口时，可分别调整 `Temperature`、最大输出 Token、上下文消息条数与上下文 Token 预算上限。
- **外观、语言与桌面常驻**：
  - 支持 **跟随系统 / 暖纸浅色 / 炭黑暗色** 同步换肤与 **简体中文 / 繁體中文 / English** 三语实时切换；
  - Windows / macOS 桌面端支持关闭窗口时 **最小化到系统托盘**（默认开启，方便后台保持外部 IM 与主动关心在线）、自动记住窗口位置与尺寸、单实例防重复启动。
- **多端云同步（OneDrive & WebDAV + 可选 E2EE）**：
  - 前往 **设置 → 备份与恢复** 可启用 **OneDrive**（OAuth 2.0 PKCE 浏览器登录或设备码登录，隔离存于 AppFolder）或 **WebDAV**（内置坚果云 / Nextcloud / Alist / 自建 NAS 预设）；
  - 支持聊天记录、记忆、图片与自定义头像跨设备同步、冲突自动合并、最近 5 版云端历史回滚、启动静默拉取与对话后自动防抖推送，以及可选的 **AES-256-GCM 端到端加密**（密钥仅留在本机）。
- **本地 JSON 备份与恢复**：依然支持随时导出单文件 `.json` 备份（默认不含 API Key 以防泄露，可在弹窗按需开启），导入时支持 **合并导入** 或 **覆盖替换**。
- **自动检查更新**：启动与运行期间每 6 小时自动静默检查 GitHub Releases 新版本（支持 API 限流自动降级至公开 Web/Atom 通道），也可在 **设置 → 关于** 随时手动检查。

---

## 四、快捷键与小技巧

| 快捷键 | 适用端 | 说明 |
| :--- | :--- | :--- |
| `Ctrl + K` / `⌘ + K` | Windows / macOS | 打开**快速跳转面板**，搜索聊天记录、朋友、长期记忆和图片，或执行切换工作区、压缩上下文、新建朋友、切换主题等操作 |
| `Ctrl + F` / `⌘ + F` | Windows / macOS | 在对话页搜索当前朋友的聊天记录，点击结果定位原消息 |
| `Ctrl + V` / `⌘ + V` | Windows / macOS | 在聊天输入框直接粘贴系统截屏、网页/微信复制的图片或本地图片文件 |
| `Enter` | Windows / macOS | 发送当前输入框中的消息 |
| `Shift + Enter` | Windows / macOS | 在输入框内换行而不发送 |

点击顶部搜索入口，可按朋友和日期范围筛选，起止两天都包含在内。在「图片」中留空关键词可浏览所有图片消息，输入关键词可搜索配文。打开原消息后，点击「回到最新消息」即可返回对话底部。

---

## 五、数据安全与隐私

- **本地优先，无官方云端**：朋友人设、聊天记录、图片和长期记忆全部保存在本机 SQLite（WAL 模式）与应用私有目录中，无任何官方服务器、账号绑定或遥测收集。
- **密钥安全隔离**：API Key、外部 IM 凭据、云同步令牌与端到端加密口令均不以明文存入数据库，而是由系统原生安全密钥库加密存储（Windows DPAPI / macOS 钥匙串 / Android KeyStore / iOS Keychain 仅本机存储），且 Android 端已禁用系统自动云备份、iOS 端不随 iCloud 同步密钥。
- **自主可控的云同步**：仅在你主动启用云同步时，数据才会直连你自己的 OneDrive 或 WebDAV 网盘；开启端到端加密后，快照与媒体在离开设备前已在后台 Isolate 完成 AES-256-GCM 加密。
- **直连模型接口**：所有对话请求仅直接发往你自己配置的 API 服务商地址，不经过任何中转服务器。

---

## 六、常见问题

<details>
<summary><strong>1. 发消息时提示错误或没有反应怎么办？</strong></summary>

请先前往 **设置 → API 接口**，打开你正在使用的接口并点击 **「测试连接」**：
- 检查 **接口协议**（OpenAI 兼容 / Anthropic / Gemini）是否与服务商匹配；
- 检查 `API Key` 是否复制完整、账户是否有可用余额；
- 检查 **模型 ID** 是否拼写正确（建议直接点「拉取模型」从列表选择）；
- 检查当前网络环境是否能正常访问该 `Base URL`。

</details>

<details>
<summary><strong>2. Base URL 末尾需要自己加 <code>/v1</code> 或具体路径吗？</strong></summary>

不需要刻意纠结。无论填基础域名、带 `/v1` 的地址还是完整路径，DearFriend 都会按所选协议（OpenAI 兼容 / Anthropic / Gemini）自动规范化接口路径。

</details>

<details>
<summary><strong>3. 如何把电脑上的聊天记录、图片和朋友同步到手机或其他设备？</strong></summary>

现在有两种方式任选：
- **自动多端云同步（推荐）**：前往 **设置 → 备份与恢复 → 云端同步**，配置你自己的 **OneDrive** 或 **WebDAV**（坚果云 / Nextcloud / Alist / 自建 NAS），按需开启端到端加密（E2EE）后即可在多设备间自动同步聊天记录、长期记忆、聊天图片与自定义头像，并支持回滚最近 5 版云端快照。
- **离线本地迁移**：也可以在电脑端 **设置 → 备份与恢复 → 导出备份** 生成 `.json` 文件，传到手机后选择 **导入备份 → 合并导入** 完成迁移。

</details>

<details>
<summary><strong>4. 清空聊天记录会删掉长期记忆吗？</strong></summary>

不会。清空对话只会删除当前聊天窗口的历史消息、分段压缩片段与对话前情摘要，并重新展示开场白；你在 **记忆** 页面保存的条目录式长期记忆依然完整保留，方便你开启一段新话题而对方依然记得你。

</details>

---

## 七、开发者指南（本地运行与打包）

<details>
<summary><strong>展开查看 Flutter 本地编译、测试与 GitHub Actions 打包说明</strong></summary>

### 静态检查与单元测试
```bash
flutter pub get
flutter analyze
dart tool/run_checks.dart
```

### 运行 / 打包 Windows 桌面端
需安装 **Visual Studio 2022（勾选“使用 C++ 的桌面开发”工作负载，并确认包含 `C++ ATL for latest v143 build tools` 组件）**，且 Flutter SDK 路径不能包含非 ASCII 字符：
```powershell
flutter run -d windows
flutter build windows --release
```
构建产物位于 `build/windows/x64/runner/Release/`（可执行文件 `DearFriend.exe`）。

### 运行 / 打包 macOS 桌面端（Universal：Apple Silicon + Intel）
需在 macOS 上安装 **Xcode**（插件已通过 Swift Package Manager 管理，无需 CocoaPods）：
```bash
flutter run -d macos
flutter build macos --release
```
构建产物位于 `build/macos/Build/Products/Release/DearFriend.app`。

### 运行 / 打包 Android APK
需安装 **Android Studio & Android SDK** 并执行 `flutter doctor --android-licenses`：
```bash
flutter run -d android
flutter build apk --release
```
构建产物位于 `build/app/outputs/flutter-apk/app-release.apk`。

### 运行 / 打包 iOS（iOS 15.0+）
需在 macOS 上安装 **Xcode**（插件已通过 Swift Package Manager 管理，无需 CocoaPods）：
```bash
flutter run -d ios
flutter build ios --release --no-codesign
```
构建产物位于 `build/ios/iphoneos/Runner.app`（如需签名为 `.ipa` 上架或安装到真机，可在 Xcode 打开 `ios/Runner.xcworkspace` 配置开发团队签名后 Archive，或执行 `flutter build ipa`）。

### 云端手动打包（GitHub Actions）
仓库内置 `.github/workflows/build.yml`（全平台发版）与 `.github/workflows/build-single.yml`（单平台打包，均不随 `git push` 自动触发）。需要打包时，前往 GitHub 仓库的 **Actions** 页面手动点击 **Run workflow**，自动产出：
- Windows：`DearFriend-<版本号>-windows-x64-setup.exe`（安装程序）、`DearFriend-<版本号>-windows-x64.zip`（便携版）
- macOS Universal：`DearFriend-<版本号>-macos-universal.dmg`
- Android：`DearFriend-<版本号>-arm64-v8a.apk`、`armeabi-v7a.apk`、`x86_64.apk`
- iOS：`DearFriend-<版本号>-ios-unsigned.ipa`（未签名 IPA）

</details>

---

## 许可证

除另有说明外，DearFriend 项目有权授权的源代码采用 [Mozilla Public License 2.0（MPL-2.0）](./LICENSE)。

> This Source Code Form is subject to the terms of the Mozilla Public
> License, v. 2.0. If a copy of the MPL was not distributed with this
> file, You can obtain one at https://mozilla.org/MPL/2.0/.

第三方依赖和第三方代码沿用各自的许可证。除非另有明确授权，DearFriend 的应用图标、标识及内置默认头像不在本代码许可证的授权范围内。
