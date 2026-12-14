# AGENTS.md

给在这个仓库里工作的 AI agent 看的施工说明。人读的开发指南见
[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)，这里只讲「怎么做才不会踩坑」。

本机私有的路径与环境细节可以放在 `AGENTS.local.md`，并自行加进
`.git/info/exclude`（仓库的 `.gitignore` 里没有这条，别指望它自动被忽略）。

---

## 1. 环境要求

| 依赖 | 版本 | 说明 |
|---|---|---|
| Flutter | **3.50.3 stable** | `pubspec.yaml` 要求 `sdk: ^3.14.3`，对应 Dart 3.14.3 |
| Dart | 3.14.3 | 由 Flutter 自带 |
| Visual Studio Build Tools 2022 | 17.14+，含 **VCTools + ATL** | 桌面构建必需 |
| Windows SDK | 10.0.26100 或更新 | |

**ATL 容易漏。** 只装 “C++ 生成工具” 工作负载是不够的，
`flutter_secure_storage_windows` 依赖 `atlstr.h`，缺了会报：

```
error C1083: 无法打开包括文件: "atlstr.h"
```

在 Visual Studio Installer 里补上「C++ ATL for latest v143 build tools」。

Android 构建需要额外装 Android SDK，但日常开发只做 Windows 桌面的话可以不管。

### Flutter SDK 不能放在含非 ASCII 字符的路径下

这是**最容易踩且最容易被忽略**的坑。SDK 放在中文路径时，`flutter test` / `build` 会失败：

```
impellerc failure: Compilation failed for target: RuntimeStageVulkan
'#include' : Included file not found. for header name: flutter/runtime_effect.glsl
```

原因：`impellerc`（Flutter 的 shader 编译器）把路径按 ANSI 而非 UTF-8 处理，
中文被解成乱码，连 Flutter 自带的 `ink_sparkle.frag` 都定位不到。

**项目路径本身含中文没问题**，只有 SDK 路径敏感。把 Flutter 装到 `C:\src\flutter`
或 `D:\flutter_sdk` 这类纯 ASCII 路径即可。

## 2. 命令

```bash
flutter pub get
flutter analyze         # 提交前必跑，当前基线是 0 issue
flutter test            # 提交前必跑，全过才算干净
flutter build windows --debug
```

产物在 `build/windows/x64/runner/Debug/DearFriend.exe`。

如果 shell 里设了 `HTTP_PROXY`，`flutter test` 的本地 WebSocket 会被代理截走，
报 `SocketException ... 127.0.0.1:<port>`。跑测试前设 `NO_PROXY=127.0.0.1,localhost,::1`。

## 3. 代码约定

### 颜色一律走 `WarmPalette`

`lib/app/theme.dart` 里的 `WarmPalette` 是 `ThemeExtension`，通过 `context.warm` 取。
**不要在常规 UI 里写字面量颜色**——`Colors.white` / `Color(0xFF252320)` 这类硬编码
在亮暗主题下不会变，换肤后会留下「没跟着变」的色块。

```dart
final warm = context.warm;
Container(color: warm.canvas)   // ✅
Container(color: const Color(0xFF252320))  // ❌
```

例外：刻意设计的高对比反色浮层与元素（如 Clade 深炭色 Tooltip / Toast 的 `#181715` 底与 `#FAF9F5` 字、错误 toast 的白字）可以硬编码，但要注释说明设计意图。

### 颜色不要放进 `AnimatedContainer`

`MaterialApp` 已经用 `themeAnimationDuration` 给主题切换做了颜色补间。
如果组件的 `AnimatedContainer` 里也放主题色，就是**两层补间串起来**，
换肤时这块会比别处慢半拍：

```dart
// ❌ 颜色 + 尺寸一起动画 → 换肤时滞后
AnimatedContainer(
  duration: CladeMotion.base,
  decoration: BoxDecoration(color: warm.canvas),
  width: open ? 248 : 0,
)

// ✅ 颜色静态由 Theme 驱动，只让尺寸动
AnimatedSize(
  duration: CladeMotion.base,
  child: SizedBox(
    width: open ? 248 : 0,
    child: Container(decoration: BoxDecoration(color: warm.canvas)),
  ),
)
```

对于同时涉及主题色与聚焦/高亮过渡的容器（如 `ChatComposer`），优先用单层
`TweenAnimationBuilder<double>` 只动画化标量进度（`0.0 → 1.0`）并在 builder 里
读取 `warm.*` 配色，既能保证换肤同步，也避免把无背景色的内层 `BoxShadow` 染进内容区。

### 动效时长用 `CladeMotion`

`lib/app/theme.dart` 里定义好了，不要自己写数字：

| 常量 | 值 | 用途 |
|---|---|---|
| `fast` | 140ms | hover、按钮反馈、小状态切换 |
| `base` | 200ms | 面板展开、侧栏收折 |
| `themeSwitch` | 240ms | 主题切换（`MaterialApp.themeAnimationDuration`） |
| `page` | 260ms | 页签切换、页面级转场 |

曲线统一用 `CladeMotion.editorial`（`Cubic(0.22, 1.0, 0.36, 1.0)`）。

圆角用 `CladeRadius`（modal 20 / card 16 / box 14 / tile 12 / row 11 / tooltip 10 / pill 9 / control 8）。

### 文案必须过 `AppL10n`

`lib/app/app_l10n.dart` 支持简中 / 繁中 / 英三语，用 `_pick(zhHans, zhHant, en)`：

```dart
Text(context.l10n.contextLimitLabel)   // ✅
Text('上下文预算')                       // ❌ 切到英文就露馅
```

新增文案三个语言都要填，不要留空。

### 页签切换的过渡

`HomeScreen` 的页签用 `AnimatedSwitcher`（`CladeMotion.page` + `CladeMotion.editorial`）。
默认实现是两页半透明内容直接叠着淡，旧页文字会透到新页上，看起来像「残留」。
当前实现保持入场页与退场页完全一致的节点结构（`IgnorePointer -> FadeTransition -> ColoredBox(color: warm.canvas) -> child`），避免退场时销毁重建旧页状态：退场页固定 `kAlwaysCompleteAnimation` 静止不淡出，新页带不透明底色在 `FadeTransition` **内侧**平滑淡入覆盖。

两个坑：
- 不要把 `ColoredBox` 放到 `FadeTransition` 外侧，否则切换瞬间不透明底就会盖死旧页，先闪一下空白再淡入新页；
- `transitionBuilder` 拿到的 `animation` **已经套过** `switchInCurve`，不要再包一层 `CurvedAnimation`——那是双重缓动，而且每次 build 都会新建一个不会 dispose 的 `CurvedAnimation`。

### 数据库改了要升版本

`DatabaseHelper._dbVersion` 加一，并在 `_onUpgrade` 里写迁移。
**只加列、不删列**，老库要能无损升级。

## 4. git 工作流

```bash
git switch -c fix/xxx               # 开分支，不要在 main 上直接改
git add -A && git commit
git push -u origin <branch>          # 推到自己的 fork，再向上游开 PR
```

提交信息沿用仓库既有风格：英文 Conventional Commits，`type(scope): 描述`。
正文可以写中文，说明为什么这么改。

```
fix(ui): keep tab switch from leaving ghost text

具体说明为什么这么改、改了什么。
```

### Windows 换行符

`core.autocrlf=true` 时，Flutter 的 `pub get` / `build` 会用 LF 重写下面这几个
生成文件，而 git 期望工作区是 CRLF，于是 `git status` 冒出几个假 `M`
（`git diff` 是空的、`git hash-object` 也和索引一致）：

```
windows/flutter/generated_plugin_registrant.cc
windows/flutter/generated_plugin_registrant.h
windows/flutter/generated_plugins.cmake
macos/Flutter/GeneratedPluginRegistrant.swift
```

仓库根目录的 `.gitattributes` 已为这四个文件声明 `text eol=lf`，避免 Windows
下 `git status` 出现假改动。如果换新环境仍偶尔遇到换行符漂移，提交前先检查 `git diff`
并用 `git checkout --` 清理。

### 不要跑 `dart format`

这个仓库没按 Dart 官方格式排过版。跑一次 `dart format` 会把整个文件重排，
diff 炸成几百行纯缩进变更，既难看也无法跟上游干净合并。手写缩进保持现状即可。

## 5. 已知问题

以下问题已知但**尚未修复**，接手前先看一眼：

| 问题 | 位置 | 影响 |
|---|---|---|
| CI 的 actions 按 tag 固定 | `.github/workflows/*.yml` | `@v4`、`@v2` 可被改指向，建议 pin 到 commit SHA |
| `baseUrl` 无 scheme 校验 | `lib/data/models/api_provider.dart` | 填 `http://` 在 macOS 上会明文传 Bearer token |
| 记忆写进 system prompt | `lib/services/prompt_builder.dart` | 模型输出可能被持久化成系统级指令 |
| 备份导入无边界 | `api_provider.dart` 的 `fromJson` | `maxTokens`、`contextTokenLimit` 不做上限夹取 |

> Android release 签名已在 `fix(android): use consistent release signing keystore`
> 中统一为 `key.properties` 方式，不再用 debug keystore，见
> `android/key.properties.example`。

## 6. 安全相关

- **API Key 存平台密钥库**（`lib/data/repositories/secret_store.dart`），
  数据库的 `api_key` 列恒为空串，不要往里面写真实 key。
- **Android 禁止备份**（`allowBackup="false"` + `dataExtractionRules`），
  因为备份会把数据库带走。
- 备份导出默认**不含 API Key**（`includeProviders: false`），此行为有测试保护，不要改。
- 日志、错误提示、任何要展示给用户或写进文件的字符串里，都不要带出 key 或 token。
