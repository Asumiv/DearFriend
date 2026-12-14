<div align="center">

<img src="docs/images/logo.png" width="140" alt="DearFriend Logo" />

# DearFriend

**一款极简、温润风格的纯聊天 AI 伴侣客户端**

支持 **Windows** · **macOS (Apple Silicon & Intel)** · **Android** · **iOS (15.0+)**

自带 API（BYOK）· 拟人分段回复 · 透明长期记忆 · 纯本地存储

[下载安装](#一下载与安装) · [三步快速上手](#二三步快速上手) · [功能使用指南](#三功能使用指南) · [快捷键](#四快捷键与小技巧) · [常见问题](#六常见问题) · [源码构建](#七开发者指南本地运行与打包)

**简体中文** · [English](README.en.md)

</div>

---

## 界面预览

### 对话工作区
安静纯粹的聊天画布，左侧切换朋友与查看当前接口，输入框左下角可随时开关「拟人分段」模式，右上角直达当前朋友的记忆库与人设编辑。

![对话界面预览](docs/images/preview-chat.png)

### 朋友画廊
每位朋友都有独立的性格设定、头像、聊天节奏、专属模型与完全隔离的长期记忆库，随时新建或切换聊天对象。

![朋友画廊预览](docs/images/preview-friends.png)

### 设置与接口配置
在一个页面内完成 OpenAI 兼容接口管理、暖纸浅色 / 炭黑暗色主题切换、三语界面切换、自动记忆整理与本地 JSON 备份迁移。

![设置界面预览](docs/images/preview-settings.jpg)

---

## 核心特性

- **纯粹聊天，没有干扰**：只做自然有温度的纯文字对话，没有复杂插件、工具调用或花哨弹窗，打开就能安心聊。
- **自带 API（BYOK）**：支持任意 OpenAI 兼容接口（内置 **OpenAI、DeepSeek、OpenRouter、硅基流动** 预设，也支持各类中转站），一键拉取模型列表与测试连接。
- **拟人分段 & 流式双模式**：开启「拟人分段」后，AI 会像真人在聊天软件里一样分多条短气泡回复并模拟打字节奏；也可以一键切换为标准逐字流式输出。
- **多角色独立记忆**：自由创建多个不同性格的朋友，每位朋友的对话记录、前情摘要和长期记忆彼此隔离，且所有记忆均可手动查看、编辑、开关或删除。
- **多语言与明暗双主题**：支持 **简体中文 / 繁體中文 / English** 实时切换，以及 **暖纸浅色 / 炭黑暗色 / 跟随系统** 外观主题。
- **纯本地存储，隐私可控**：所有聊天与记忆均保存在本机，API Key 存于操作系统原生安全密钥库，支持随时导出 JSON 备份跨设备迁移。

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

DearFriend 采用自带接口（BYOK）模式，软件本身不绑定任何账号或订阅，按下面三步配置好自己的 API 即可开始聊天：

### 第 1 步：配置你的 API 接口
1. 打开 DearFriend，点击顶部导航栏的 **「设置」**。
2. 在 **API 接口配置** 区域点击 **「+ 添加接口」**（或点击虚线框 **「新增接口」**）。
3. 填写接口信息：
   - **快捷预设**：首次添加可直接点击顶部的 `OpenAI`、`DeepSeek`、`OpenRouter` 或 `SiliconFlow` 标签，自动填入地址和推荐模型。
   - **自定义中转站**：在 `Base URL` 中填入服务商提供的地址即可（填 `https://你的域名` 或 `https://你的域名/v1` 均可，程序会自动补全路径）。
   - **填写 API Key**：粘贴你的密钥（可点击右侧眼睛图标核对）。
   - **选择模型**：点击输入框右侧的 **「拉取模型」** 自动获取可用模型列表并从下拉框选择，也可以直接手动输入模型 ID。
4. 点击左下角 **「测试连接」** 确认返回成功，最后点击 **「保存配置」**。

> 小贴士：你可以添加多个 API 接口，点击某张接口卡片即可将其设为全局**默认**接口；也可以在朋友编辑页为不同朋友分别指定不同的模型接口。

### 第 2 步：选择或创建一位朋友
- 软件初次打开已内置两位开箱即聊的默认朋友（嘴硬心软的蓝色小鲸鱼娘 **大肥鱼**、脑洞很大的聊天搭子 **苏夏**），在左侧列表点击即可开聊。
- 如果你想打造专属聊天对象，点击顶部 **「朋友」** → **「+ 创建新朋友」**，可以自由定制：
  - **头像与基本信息**：上传本地图片作为头像，或选择 Emoji + 暖色底板，填写姓名与一句话简介。
  - **对你的称呼与开场白**：设定对方平时怎么称呼你，以及初次见面或清空对话后的第一句话。
  - **性格人设（System Prompt）**：用自然语言描述对方的性格、说话风格、背景故事或相处方式。
  - **绑定接口与回复节奏**：可为这位朋友单独绑定某个 API 接口，并决定默认使用「拟人分段」还是「流式输出」。

### 第 3 步：开始对话
切回顶部的 **「对话」** 页面，在底部输入框打字发送即可开始聊天。手机端可通过左上角菜单按钮滑出侧边栏切换朋友。

---

## 三、功能使用指南

### 1. 对话：更像真人的聊天体验
- **切换回复节奏（拟人分段 vs 流式输出）**：
  - 点击输入框左下角的 **「拟人分段」** 按钮可随时开关。
  - **开启时**：AI 会将回复自然拆成多条短消息依次弹出，并伴随「正在输入...」的停顿感；如果不想等，直接点击输入提示旁的 **「立即显示」** 即可马上展开全部气泡。
  - **关闭时**：以标准 SSE 流式逐字输出单条完整回复。
- **单条消息操作**：
  - 桌面端将鼠标悬停在气泡上，手机端长按气泡，即可进行 **复制内容**、**重新生成回复**（仅最新一条 AI 回复）或 **删除单条消息**。
- **顶部快捷工具**：
  - 对话区右上角显示当前朋友的 **记忆条数**（点击直达记忆库）、**编辑人设** 按钮，以及 **更多菜单**（可清空当前对话记录）。

### 2. 记忆：透明、可控的长期记忆库
在顶部进入 **「记忆」** 工作区，可以看到当前朋友记住的所有内容，所有记忆完全公开透明、由你掌控：
- **对话前情摘要**：概括你们之前聊过的背景脉络，支持点击手动修改或润色。
- **条目录式长期记忆**：按 **偏好**、**经历**、**关系**、**约定**、**其他** 五类归档，支持按分类筛选。你可以随时：
  - **手动新增 / 编辑 / 删除** 任意一条记忆；
  - **单独开关** 某条记忆（关闭后不会发给 AI，但仍保留记录）；
  - 点击 **一键提炼**，让模型立刻从近期对话中总结新的长期记忆。
- **自动后台静默整理**：前往 **设置 → 长期记忆**，开启自动整理后，可自由拖动滑块设置每 **4～30 轮** 对话自动在后台整理一次记忆，无需手动操心。

### 3. 设置：参数微调、外观与跨设备迁移
- **模型高级参数**：在编辑某个 API 接口时，可分别调整：
  - `Temperature`（`0.0` ～ `1.5`）：数值越低回答越稳重克制，越高越活泼有创意（默认 `0.85`）。
  - **上下文携带条数**（`6` ～ `80` 条）：控制每次发送给 AI 的历史消息数量，数值越大记性越好、消耗 Token 也越多（默认 `30` 条）。
- **外观与语言**：
  - 在 **设置 → 外观主题** 中可选 **跟随系统 / 暖纸浅色 / 炭黑暗色**，也可以随时点击窗口右上角的月亮/太阳图标一键切换。
  - 在 **设置 → 界面语言** 中可即时切换 **简体中文 / 繁體中文 / English**。
- **本地备份与换机迁移**：
  - 在 **设置 → 本地备份** 点击 **导出备份**，会将所有朋友人设、聊天记录与长期记忆打包为一个 `.json` 文件（**默认不包含 API Key** 以防密钥泄露；如需一起迁移，可在弹窗中手动打开开关）。
  - 在新设备上点击 **导入备份** 并选择该 `.json` 文件，支持 **合并导入**（保留现有数据并补充导入内容）或 **覆盖替换**（清空当前数据后完全恢复）两种模式。

---

## 四、快捷键与小技巧

| 快捷键 | 适用端 | 说明 |
| :--- | :--- | :--- |
| `Ctrl + K` / `⌘ + K` | Windows / macOS | 打开**快速跳转面板**，支持模糊搜索切换朋友、跳转工作区、新建朋友或切换明暗主题 |
| `Enter` | Windows / macOS | 发送当前输入框中的消息 |
| `Shift + Enter` | Windows / macOS | 在输入框内换行而不发送 |

---

## 五、数据安全与隐私

- **纯本地存储**：朋友人设、聊天记录和长期记忆全部保存在本机 SQLite 数据库中，无任何云端账号与远程收集。
- **密钥安全隔离**：API Key 不会以明文保存在数据库中，而是由系统原生安全密钥库加密存储（Windows DPAPI / macOS 钥匙串 / Android KeyStore / iOS Keychain 仅本机存储），且 Android 端已禁用系统自动云备份、iOS 端不随 iCloud 同步密钥。
- **直连接口**：所有对话请求仅直接发往你自己配置的 API 服务商地址，不经过任何中转服务器。

---

## 六、常见问题

<details>
<summary><strong>1. 发消息时提示错误或没有反应怎么办？</strong></summary>

请先前往 **设置 → API 接口**，打开你正在使用的接口并点击 **「测试连接」**：
- 检查 `API Key` 是否复制完整、账户是否有可用余额；
- 检查 **模型 ID** 是否拼写正确（建议直接点「拉取模型」从列表选择）；
- 检查当前网络环境是否能正常访问该 `Base URL`。

</details>

<details>
<summary><strong>2. Base URL 末尾需要自己加 <code>/v1</code> 或 <code>/chat/completions</code> 吗？</strong></summary>

不需要刻意纠结。无论填 `https://api.deepseek.com`、`https://api.deepseek.com/v1` 还是完整路径，DearFriend 都会自动规范化为标准的 OpenAI 兼容接口路径。

</details>

<details>
<summary><strong>3. 如何把电脑上的聊天记录和朋友同步到手机？</strong></summary>

因为 DearFriend 是纯本地客户端，没有云同步服务器。你可以在电脑端进入 **设置 → 本地备份 → 导出备份** 生成 `.json` 文件，传到手机后在手机端 **设置 → 本地备份 → 导入备份** 选择「合并导入」即可完成迁移。

</details>

<details>
<summary><strong>4. 清空聊天记录会删掉长期记忆吗？</strong></summary>

不会。清空对话只会删除当前聊天窗口的历史消息与对话前情摘要，并重新展示开场白；你在 **记忆** 页面保存的条目录式长期记忆依然完整保留，方便你开启一段新话题而对方依然记得你。

</details>

---

## 七、开发者指南（本地运行与打包）

<details>
<summary><strong>展开查看 Flutter 本地编译、测试与 GitHub Actions 打包说明</strong></summary>

### 静态检查与单元测试
```bash
flutter pub get
flutter analyze
flutter test
```

### 运行 / 打包 Windows 桌面端
需安装 **Visual Studio 2022（勾选“使用 C++ 的桌面开发”工作负载）**：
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
