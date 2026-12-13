# AGENTS.md

给在这个仓库里工作的 AI agent 看的施工说明。人读的开发指南见
[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)，这里只讲「怎么做才不会踩坑」。

本机私有的路径与环境细节放在 `AGENTS.local.md`（不进仓库），两份会一起加载。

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
flutter test            # 当前基线 14 个测试全过
flutter build windows --debug
```

产物在 `build/windows/x64/runner/Debug/DearFriend.exe`。

如果 shell 里设了 `HTTP_PROXY`，`flutter test` 的本地 WebSocket 会被代理截走，
报 `SocketException ... 127.0.0.1:<port>`。跑测试前设 `NO_PROXY=127.0.0.1,localhost,::1`。

## 3. 代码约定

### 颜色一律走 `WarmPalette`

`lib/app/theme.dart` 里的 `WarmPalette` 是 `ThemeExtension`，通过 `context.warm` 取。
**不要在 UI 里写字面量颜色**——`Colors.white` / `Color(0xFF181715)` 这类硬编码
在亮暗主题下不会变，换肤后会留下「没跟着变」的深色块。

```dart
final warm = context.warm;
Container(color: warm.canvas)   // ✅
Container(color: const Color(0xFF181715))  // ❌
```

例外：故意的反色元素（如错误 toast 的白字）可以硬编码，但要注释说明为什么。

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

`AnimatedContainer` 留给真正的交互态（hover、聚焦、选中高亮）。

### 动效时长用 `CladeMotion`

`lib/app/theme.dart` 里定义好了，不要自己写数字：

| 常量 | 值 | 用途 |
|---|---|---|
| `fast` | 140ms | hover、按钮反馈、小状态切换 |
| `base` | 200ms | 面板展开、页签切换 |
| `themeSwitch` | 240ms | 主题切换（`MaterialApp.themeAnimationDuration`） |
| `page` | 260ms | 页面级转场 |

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

`HomeScreen` 的页签用 `AnimatedSwitcher`。默认实现是两页半透明内容直接叠着淡，
旧页文字会透到新页上，看起来像「残留」。`transitionBuilder` 里给每页套一张
不透明底（`ColoredBox(color: warm.canvas)`）就能得到干净的溶解。

### 数据库改了要升版本

`DatabaseHelper._dbVersion` 加一，并在 `_onUpgrade` 里写迁移。
**只加列、不删列**，老库要能无损升级。

## 4. git 工作流

```bash
git switch main
git pull --ff-only upstream main    # 拉上游更新
git switch -c fix/xxx               # 开分支，不要在 main 上直接改
git add -A && git commit
git push -u origin <branch>
```

fork 后本地有两个 remote：

- `origin` → 自己的 fork（可推）
- `upstream` → 上游仓库（只读，用来同步）

提交信息用英文 subject + 中文正文：

```
fix(ui): 页签切换不再重叠

具体说明为什么这么改、改了什么。
```

### Windows 换行符

仓库里 `.gitattributes` 已把 Flutter 生成的这四个文件固定为 LF：

```
windows/flutter/generated_plugin_registrant.cc
windows/flutter/generated_plugin_registrant.h
windows/flutter/generated_plugins.cmake
macos/Flutter/GeneratedPluginRegistrant.swift
```

没这个声明时，`core.autocrlf=true` 会让 `pub get` / `build` 之后 `git status`
冒出四个假 `M`（`git diff` 是空的）。加了之后状态就干净了。

### 不要跑 `dart format`

这个仓库没按 Dart 官方格式排过版。跑一次 `dart format` 会把整个文件重排，
diff 炸成几百行纯缩进变更，既难看也无法跟上游干净合并。手写缩进保持现状即可。

## 5. 已知问题

以下问题已知但**尚未修复**，接手前先看一眼：

| 问题 | 位置 | 影响 |
|---|---|---|
| release 用 debug keystore 签名 | `android/app/build.gradle.kts:36` | 任何人能用公开的 debug key 签出同包名 APK |
| CI 的 actions 按 tag 固定 | `.github/workflows/*.yml` | `@v4`、`@v2` 可被改指向，建议 pin 到 commit SHA |
| `baseUrl` 无 scheme 校验 | `lib/data/models/api_provider.dart` | 填 `http://` 在 macOS 上会明文传 Bearer token |
| 记忆写进 system prompt | `lib/services/prompt_builder.dart` | 模型输出可能被持久化成系统级指令 |
| 备份导入无边界 | `api_provider.dart` 的 `fromJson` | `maxTokens`、`contextTokenBudget` 不做上限夹取 |

## 6. 安全相关

- **API Key 存平台密钥库**（`lib/data/repositories/secret_store.dart`），
  数据库的 `api_key` 列恒为空串，不要往里面写真实 key。
- **Android 禁止备份**（`allowBackup="false"` + `dataExtractionRules`），
  因为备份会把数据库带走。
- 备份导出默认**不含 API Key**（`includeProviders: false`），此行为有测试保护，不要改。
- `read_image` 等工具的返回值里不要打印 key、token 之类的敏感字符串。
