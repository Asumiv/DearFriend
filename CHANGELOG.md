# 更新日志 / Changelog

## 2.3.0

### 中文更新日志

- **在记忆页查找 QQ 群成员。** 按成员、群号或机器人绑定名称搜索，按群筛选，查看最近互动时间、消息数和记忆数。
- **按成员清除长期记忆。** 确认后会一并删除该成员已归档和待审核的记忆，操作无法撤销。聊天记录会保留，日后仍可能从中提炼记忆。
- **改进启动恢复。** 遇到早期预览版数据时，可在启动页查看手动恢复步骤。Windows 用户在符合安全条件时还可以确认归档旧数据，归档成功后应用会自动重试启动。
- **修复停止生成时的保存问题。** 停止操作会等待已生成的回复内容保存完毕。

**从 2.2.0 之前的版本升级请先备份。** 共用 OneDrive 或 WebDAV 同步目录的设备请先暂停同步，全部升级后再恢复。旧版无法读取新版受保护的同步记录和备份。

### English Release Notes

- **Find QQ group members on the Memory screen.** Search by member, group ID, or bot binding name. Filter by group and see when you last interacted, along with message and memory counts.
- **Clear one member’s long-term memories.** Confirming permanently deletes that member’s memories, including archived and pending items. Chat history stays available and may be used to extract memories again.
- **Recover from startup issues with early preview data.** The startup screen now offers manual recovery instructions. On Windows, if safety checks pass, you can confirm an archive of the old data. The app retries startup once the archive is complete.
- **Save partial replies when stopping generation.** The stop action now waits for the generated text to finish saving.

**Back up before upgrading from versions earlier than 2.2.0.** If devices share a OneDrive or WebDAV folder, pause sync until all devices have upgraded. Older versions cannot read the new protected sync records or backups.

## 2.2.0

### 中文更新日志

- **QQ 群聊按成员分开记忆。** QQ 官方机器人和 OneBot v11 的新群聊分别按绑定、群和成员读取历史及长期记忆，不与其他成员或私聊混用。旧版没有保存足够的身份信息，无法可靠区分旧群聊和旧私聊；无法归属的旧 QQ 内容仍可查看，但不会自动进入私聊的模型上下文。
- **拟人分段更自然。** 普通对话启用拟人分段时，每轮随机以 1～4 句为目标；合并的短句用空格衔接，长文、段落、列表和代码仍保留结构。
- **记忆整理遇到不完整回复时更稳妥。** 兼容接口意外返回分段数据时只读取正文；结果被截断时，在配置额度允许的情况下最多重试一次。无法获得有效结果时，不覆盖已有记忆或推进压缩水位。

**升级前请备份。** 新版将数据库和还可读取的应用内图片复制到独立的本地配置，保留旧文件。使用同一个 OneDrive / WebDAV 同步目录的设备，请先暂停旧版同步，全部升级后再恢复。旧版无法读取受保护的新同步记录或备份，也不会看到新版产生的本地聊天。请勿轮流用新旧版本处理同一份数据；如需回退，请在独立配置中恢复升级前备份。普通 JSON 备份不包含草稿或本地图片原件；如启动时提示恢复早期预览版数据，请按提示归档数据库及伴随文件后再重试。

### English Release Notes

- **Keep QQ group history and memories separate by member.** New group chats on QQ Official Bot and OneBot v11 use separate history and long-term memories for each bot binding, group, and member, separate from private chats. Older versions did not record enough identity information to distinguish old group and private chats. Unattributed QQ content stays readable but is not automatically sent as private-chat model context.
- **More natural paced replies.** In everyday conversation, paced replies aim for a random one to four sentences per turn. Merged fragments are joined with spaces, while long passages, paragraphs, lists, and code keep their structure.
- **Safer handling of incomplete memory replies.** If a compatible endpoint unexpectedly streams a response, memory processing reads only the answer. Truncated replies can be retried once within the configured limit. An unusable answer does not overwrite saved memories or advance the compression point.

**Back up before upgrading.** The app copies the database and available app-managed images into a separate local profile, leaving the original files in place. If devices share a OneDrive or WebDAV sync folder, pause sync on older clients, upgrade every device, then resume. Older clients cannot read the new protected sync records or backups, or see chats created in the new local profile. Do not alternate between versions on the same data; to roll back, restore a pre-upgrade backup into a separate profile. Standard JSON backups do not include drafts or original local image files. If startup asks to recover early preview data, follow the on-screen steps to archive its database and companion files before retrying.

## 2.1.0

### 中文更新日志

- **长聊天更好翻阅。** 进入对话先显示最近 80 条，上滑每次再读 50 条。搜索命中可直接跳到附近；返回搜索前的位置，或切换朋友后继续阅读，不用从头找。新增日期分隔、时间显示设置、长消息折叠和代码块单独复制。
- **每位朋友都有聊天相册。** 按月浏览历史图片，查看时可跳回原消息或保存原图。桌面支持批量导出，Windows 和 macOS 还可复制图片到剪贴板。
- **在设置里看本地空间。** 查看各分类和单个朋友的空间用量，可清理应用的临时缓存或导出备份。未引用图片只提供检查，不会自动删除。
- **上下文与模型路由更准确。** 聊天请求按压缩水位读取有效历史，不再反复读取整段对话；用量估算跟随实际接口和模型，并将独立图片识别的估算与主请求分开。默认聊天接口也会跟随所选接口卡片。
- **同步与消息修复。** 修复部分 OneDrive 同步在创建目录时报 HTTP 400 的问题。新生成的普通文字回复会用空格连接软换行，保留段落、列表、代码和原有的分气泡；修复 QQ 私聊主动问候的分气泡。

升级前建议先导出本地备份。首次启动会自动升级本地数据库。草稿和待跟进事项仍只保存在当前设备，不随备份或云同步迁移。

### English Release Notes

- **Read long conversations more easily.** Open the latest 80 messages and load 50 more at a time as you scroll up. Search opens near the matching message; return to your previous reading position after search or when switching friends. Chats now have date separators, timestamp settings, collapsible long messages, and a separate copy button for code blocks.
- **A chat album for each friend.** Browse images by month, jump back to the source message, and save originals. Batch export is available on desktop, and image copying is supported on Windows and macOS.
- **See what's using local storage.** Check usage by category and by friend, clear temporary app cache, or export a backup. The album can flag unreferenced images for inspection; it doesn't delete them automatically.
- **More accurate context and model routing.** Requests read relevant history after compression instead of repeatedly loading the full conversation. Usage estimates follow the actual endpoint and model, with separate estimates for independent image recognition. The default chat endpoint follows the selected provider card.
- **Sync and messaging fixes.** Fixed an HTTP 400 error when creating some OneDrive sync folders. New plain-text replies replace soft line breaks with spaces while preserving paragraphs, lists, code, and separate bubbles. Proactive QQ direct messages now keep their bubble breaks.

We recommend exporting a local backup before upgrading. The local database upgrades automatically on first launch. Drafts and pending follow-ups still stay on this device and are excluded from backups and cloud sync.

## 2.0.0

### 中文更新日志

- **找回聊天和草稿**。用 `Ctrl/⌘ + K` 搜索朋友、消息、记忆和图片，用 `Ctrl/⌘ + F` 查找当前对话。每位朋友的文字和图片草稿会在本机分别保存，重启后可以接着写。
- **决定哪些内容进入对话**。可以引用、收藏、置顶消息，也可以把指定消息排除在模型上下文之外。长期记忆支持设置重要程度、给临时记忆设定到期日，以及审核冲突。
- **管理朋友和约定**。支持分组、标签、备注、拖动排序、免打扰和归档。可为单个朋友开启本地事件识别，每件事经你允许后才会在应用内跟进一次。
- **同步前先看差异**。可以对照本机和云端的记录，逐项决定保留哪一份。自动同步遇到冲突时会暂停，等待你选择。
- **备用接口和用量统计**。可分别授权故障转移和独立图片识别，并按配置的费率估算费用。两项转发功能默认关闭。
- **界面与稳定性**。统一朋友管理、事件跟进和设置页的样式，修复窄窗口下朋友列表入口消失、搜索快捷键失效和压缩记忆用量显示错误等问题。

升级前建议先导出本地备份。首次启动会自动升级本地数据库。草稿和待跟进事项只保存在当前设备，不随备份或云同步迁移。

### English Release Notes

- **Find conversations and resume drafts.** Use `Ctrl/⌘ + K` to search friends, messages, memories and images, or `Ctrl/⌘ + F` to search the current chat. Each friend's text and image drafts survive restarts on this device.
- **Control what the model sees.** Quote, favorite or pin messages, and exclude individual messages from model context. Set memory importance, give temporary memories an expiry date and review conflicting memories.
- **Organize friends and follow up on plans.** Group, tag, annotate, reorder, mute or archive friends. Enable local event detection per friend and approve each one-time in-app follow-up individually.
- **Preview cloud changes.** Compare local and cloud records before syncing and choose which version to keep for each conflict. Automatic sync pauses when conflicts need your input.
- **Choose backup endpoints and track usage.** Authorize fallback and separate image recognition independently. Both are off by default. Set model rates to estimate costs locally.
- **Interface and reliability.** Updated friend management, follow-ups and settings. Fixed missing friend navigation in narrow windows, search shortcuts losing focus and incorrect token counts for compressed memories.

We recommend exporting a local backup before upgrading. The local database upgrades automatically on first launch. Drafts and pending follow-ups stay on the current device and are excluded from backups and cloud sync.

## 1.5.5

### 中文更新日志
- **界面流畅度与交互细节全面优化**：主界面页签切换升级为懒加载保活机制（`_WorkspaceTabDeck` + `RepaintBoundary` + 隐藏页动效与主题冻结），消除在对话、朋友、记忆与设置间反复切换时的重建掉帧；收缩 `CladeBackdrop` 重绘边界与山水采样开销，并将全仓主题色过渡统一迁为单层 `TweenAnimationBuilder`，亮暗换肤更跟手；修复记忆页末行圆角与多色边框冲突导致最后一条记忆内容消失的问题；将记忆页与朋友页滚动条对齐至页面最右侧并各自绑定独立 `ScrollController`。
- **流式、图片、加解密与数据库性能优化（SQLite v8）**：流式回复拆分为 32ms 节流局部刷新，上滑看历史不再抢占滚动；云同步 PBKDF2/AES-GCM、大体积 Gzip 与大图 Base64 编码下沉至后台 Isolate 并支持 3 路小并发上传，记忆列表改为懒加载并消除图片同步磁盘探测；SQLite 无损升级至 v8，开启 WAL 模式、部分索引与批量事务写入。
- **并发可靠性、安全与云同步/IM 加固**：修复流式中断连接未中止、清会话与后台记忆提取竞态、云同步并发覆写与 E2EE 切换丢图问题，支持自定义头像跨设备同步与 `snapshotSha256` 完整性校验，新增孤儿图片/头像回收；加固 OneDrive/WebDAV 安全校验、异常凭据脱敏、API 协议与数值边界校验，以及外部 IM 白名单、心跳 ACK 与重连防泄漏机制；同步全面更新中英文 `README.md` / `README.en.md` 使用文档。

### English Release Notes
- **Smoother Tab Switching & UI Fixes**: Replaced destructive tab switching with a lazy kept-alive `_WorkspaceTabDeck` (`RepaintBoundary` caching plus offstage ticker/theme freezing) to eliminate rebuild jank across Chat, Friends, Memory, and Settings; narrowed `CladeBackdrop` repaint regions and migrated theme-colored transitions to single-layer `TweenAnimationBuilder` for lockstep light/dark theme switching; fixed a rounded non-uniform border error that hid the last memory row's content; aligned Memory and Friends scrollbars to the far right edge with dedicated `ScrollController`s.
- **Core Performance & SQLite v8 Upgrade**: Isolated streaming replies into a 32ms-throttled `ValueNotifier` (preserving scroll position when reading older history), offloaded PBKDF2/AES-GCM encryption, large Gzip compression, and image Base64 encoding to background Isolates with 3-way concurrent media uploads, converted the Memory list to lazy `SliverList.builder`, eliminated sync image disk probes, and upgraded SQLite losslessly to v8 with WAL mode, partial indexes, and batched writes.
- **Reliability, Security, Cloud Sync & IM Hardening**: Fixed stream cancellation abort, concurrent clear-chat/memory races, cloud sync write races, and E2EE merge image drops; added cross-device custom avatar sync, `snapshotSha256` verification, orphan media/avatar pruning, stronger OneDrive/WebDAV validation and credential redaction, API scheme/bounds validation, and hardened IM whitelist/heartbeat/reconnect handling; updated bilingual `README.md` and `README.en.md` guides.

## 1.5.0

### 中文更新日志
- **新增 iOS 版本支持（iOS 15.0+）**：补齐基于 Swift Package Manager 的 iOS 原生工程、`com.dearfriend.app` 标识、全套应用图标、亮暗自适应暖纸/炭黑启动屏与 Apple 隐私清单；适配 iOS Keychain 本机隔离存储（不随 iCloud 同步密钥）、苹果字体栈、相册 HEIC 图片自动兼容转码以及自定义头像相对路径持久化；同步接入 GitHub Actions 自动产出未签名 IPA（`DearFriend-1.5.0-ios-unsigned.ipa`）。
- **多端云同步（OneDrive & WebDAV）与可选端到端加密（E2EE）**：新增 OneDrive 直连（支持 OAuth 2.0 PKCE 浏览器登录与设备码登录，隔离存于 AppFolder）以及 WebDAV（内置坚果云 / Nextcloud / Alist / 自建 NAS 预设）双后端云同步；支持不可变版本快照、`If-Match` 乐观锁冲突重试、最近 5 版云端历史回滚、聊天图片增量同步、可选 AES-256-GCM 端到端加密，以及启动静默拉取与对话后自动防抖推送；SQLite 数据库无损升级至 v7（新增 `updated_at` 与 `sync_tombstones` 防删后复活）。
- **多协议模型接口支持（OpenAI / Anthropic / Google Gemini）**：在 API 接口配置中原生支持 OpenAI 兼容、Anthropic Claude（Messages API）与 Google Gemini 原生协议及快捷预设，完整覆盖流式输出、模型列表拉取与多模态图片对话，SQLite 数据库无损升级至 v6。
- **设置页重组、滚动性能大幅优化与体验修复**：将设置侧栏由 9 项精简整合为 6 项并更新「备份与恢复」文案；通过 `ValueNotifier` 导航高亮、`RepaintBoundary` 图层缓存与局部旋转齿轮重绘消除设置页滚动卡顿；修复切回对话、切换朋友及长记录下消息列表未能自动停在最新消息的问题；GitHub Releases 同步新增 Windows x64 便携版压缩包（`DearFriend-1.5.0-windows-x64.zip`）。

### English Release Notes
- **iOS Platform Support (iOS 15.0+)**: Added a Swift Package Manager-based iOS Runner project (`com.dearfriend.app`), full AppIcon set, adaptive light/dark LaunchScreen, and Apple Privacy Manifest; configured device-only iOS Keychain secret storage (no iCloud Keychain sync), Apple font stacks, compatible image transcoding for HEIC photos, and portable relative-path custom avatar persistence; integrated automated unsigned IPA builds (`DearFriend-1.5.0-ios-unsigned.ipa`) into GitHub Actions.
- **Cross-Device Cloud Sync (OneDrive & WebDAV) with Optional E2EE**: Added dual-backend cloud sync via OneDrive (OAuth 2.0 PKCE loopback & Device Code sign-in, isolated in AppFolder) and WebDAV (presets for Jianguoyun, Nextcloud, Alist, and custom NAS), featuring immutable version snapshots, `If-Match` optimistic locking, 5-version cloud rollback history, incremental chat image sync, optional AES-256-GCM end-to-end encryption, silent startup pull, and debounced post-chat push; upgraded SQLite losslessly to v7 with `updated_at` and `sync_tombstones`.
- **Multi-Protocol API Support (OpenAI / Anthropic / Google Gemini)**: Added native Anthropic Messages and Google Gemini protocol support alongside OpenAI-compatible endpoints, complete with quick presets, streaming replies, model fetching, and multimodal image attachments (lossless DB v6 migration).
- **Settings Reorganization, Scroll Performance & UX Fixes**: Consolidated Settings navigation from 9 to 6 sections with updated Backup & Restore labels; eliminated Settings scroll jank via `ValueNotifier` active-section tracking, `RepaintBoundary` layer caching, and localized gear repainting; fixed chat view always anchoring to the latest messages on open, tab return, and friend switch; added a Windows x64 portable archive (`DearFriend-1.5.0-windows-x64.zip`) to releases.

## 1.4.0

### 中文更新日志
- **连发消息合并（双向拟人聊天节奏）**：新增「设置 → 对话节奏与陪伴 → 连发消息合并」（默认开启，停顿等待 1.5 秒，支持 0.5 秒～6.0 秒微调）。在软件内或 QQ / OneBot / 微信外部 IM 通道连续发送多条短消息时，会先逐条落盘上屏并在停顿片刻后合并为一轮发送给模型；继续输入自动顺延等待，不想等也可随时点击提示条右侧的「立即回复」。
- **图片分享与多模态视觉对话**：聊天栏新增纯图标选图按钮，支持多选最多 4 张图片（JPG / PNG / WebP / GIF），并原生支持在 Windows（含系统截屏、网页/微信复制图与本地文件）和 macOS 聊天框内直接 `Ctrl+V` / `⌘+V` 或右键粘贴图片；大图自动缩放、本地 `chat_images/` 独立托管与删消息联动清理，气泡支持自适应网格与全屏缩放灯箱，OneBot v11 通道也同步支持收图转发给视觉模型；历史老图自动降级为 `[图片]` 占位以控制 Token 开销。
- **轻柔的主动关心与约定提醒**：新增纯本地调度的主动关心功能（每位朋友默认开启，默认 8 小时静默间隔，可在「编辑人设」中按角色调整 4 小时～3 天或点击「立即试发一条主动问候」，也可在对话页更多菜单一键触发）。严格遵守全局免打扰时段（默认 `23:00 — 08:00`）与「对方回复前绝不重复打扰」原则，结合长期记忆中的「约定」条目生成自然问候，支持桌面托盘系统通知、侧栏未读红点，以及向已绑定的微信 ClawBot、OneBot QQ 和 QQ 官方通道同步推送并反馈送达状态。
- **修复主界面误用后台压缩模型的问题**：修正当配置了独立的「后台压缩与记忆专用模型」时，主界面正常对话错误路由至压缩模型的 Bug，确保主对话始终使用角色绑定或全局默认主模型；SQLite 本地数据库无损升级至 v5。

### English Release Notes
- **Burst Message Merging (Two-Way Humanized Pacing)**: Added **Settings → Chat Pacing & Care → Merge burst messages** (enabled by default with a 1.5s pause window, adjustable from 0.5s to 6.0s) for both in-app chat and external IM channels. Rapid consecutive short messages appear immediately as separate bubbles and coalesce into a single LLM turn once you pause typing, with typing-activity extension and an instant **Reply now** action.
- **Image Sharing & Multimodal Vision Chat**: Added a clean icon-only image picker (up to 4 JPG/PNG/WebP/GIF images per message) plus native clipboard image pasting (`Ctrl+V` / `⌘+V` and context-menu Paste) on Windows (screenshots, copied web/WeChat images, and Explorer image files) and macOS (`NSPasteboard`). Images are stored locally with automatic downscaling, cleanup on delete, responsive bubble grids, fullscreen zoomable lightbox preview, OpenAI-compatible `image_url` assembly (gracefully degrading older photos to `[图片]` placeholders), and OneBot v11 inbound photo support.
- **Gentle Proactive Check-ins & Commitment Reminders**: Added a 100% local proactive check-in scheduler (enabled per friend by default with an 8-hour silence interval, customizable from 4h to 3d in Edit Profile, plus one-click manual test buttons). Respects global Quiet Hours (default `23:00–08:00`) and strict anti-double-text rules, naturally referencing active commitment memories, with desktop notifications, sidebar unread indicators, and optional delivery to bound WeChat ClawBot, OneBot v11, and QQ Official channels with clear delivery status toasts.
- **Fixed Chat Provider Routing Bug & Lossless DB v5 Migration**: Fixed in-app chat replies accidentally using the dedicated background compression/memory model when configured, restoring proper routing to the persona/default main provider; upgraded SQLite schema losslessly to v5.

## 1.3.6

### 中文更新日志
- **修复检查更新遭遇 GitHub API 限流失败**：针对共享代理或公共出口 IP 容易触发 GitHub API 每小时 60 次未认证限流（HTTP 403/429）的问题，新增自动降级机制——当主 API 通道受限或异常时，自动回退至 GitHub 公开 Web 发行页提取最新版本，并在发现新版本时按需从 `releases.atom` 获取整洁的纯文本更新日志，所有响应统一显式 UTF-8 解码避免乱码。
- **启动自动检查与运行期间定时检查更新**：应用启动初始化完成后自动静默检查一次更新，运行期间（含桌面端最小化到托盘常驻时）默认每 6 小时静默复查一次；发现新版本时主界面自动弹出更新详情弹窗（同一版本在本次运行中仅自动提醒一次，避免重复打扰），关闭后顶部栏继续保留「新版本」快捷入口并与「设置 → 关于」实时同步。

### English Release Notes
- **Fixed Update Check Failures Under GitHub API Rate Limits**: Added an automatic fallback when the unauthenticated GitHub REST API hits IP rate limits (HTTP 403/429), 5xx errors, or transient connection failures on shared proxy/NAT networks—seamlessly falling back to GitHub's public web `releases/latest` endpoint and fetching clean plain-text release notes from `releases.atom` when an update is available, with explicit UTF-8 decoding throughout.
- **Automatic Startup & Periodic Update Checks**: DearFriend now performs a silent update check on startup and re-checks every 6 hours while running (including while minimized to the desktop system tray). When a newer release is found, an update modal is shown once per version during the session, while a quick "New version" badge stays accessible in the masthead and stays synced with Settings → About.

## 1.3.5

### 中文更新日志
- **角色接入外部 IM 通道（QQ 官方 / OneBot v11 / 微信 ClawBot）**：新增「设置 → 外部消息通道」与角色编辑页快捷绑定入口，支持 QQ 官方机器人原生 WebSocket 直连、OneBot v11（对接 NapCatQQ 等外部协议端）以及微信官方 ClawBot（内置矢量二维码扫码授权、iLink 长轮询与原生「对方正在输入…」联动）。私聊消息与软件内主对话记录及长期记忆实时合流，支持防风控拟人分段限速、OneBot 空白名单保护与连续连接失败 5 次自动关闭机制，所有通道凭据隔离存储于系统安全密钥库，并修复了 HTTP 缺省编码导致的中文乱码。
- **桌面端最小化到系统托盘**：Windows / macOS 新增「关闭窗口时最小化到系统托盘」设置（默认开启），支持后台常驻保持外部 IM 在线，托盘菜单可一键恢复窗口或退出应用。
- **桌面端单实例防重复启动**：Windows 与 macOS 启动时自动检测已运行实例并唤醒前置原有窗口，避免重复打开导致数据库或外部消息长连接冲突。

### English Release Notes
- **External IM Channels for Personas (QQ Official / OneBot v11 / WeChat ClawBot)**: Added an External IM Channels hub in Settings plus quick per-persona binding in the Persona Editor, supporting native QQ Official Bot WebSocket gateway, OneBot v11 (e.g. NapCatQQ), and official WeChat ClawBot (built-in vector QR authorization, iLink HTTP long-polling, and native "typing…" indicators). External private chats merge seamlessly into each persona's main history and long-term memory with rate-limited humanized pacing, OneBot whitelist safeguards, automatic switch-off after 5 consecutive connection failures, OS keychain secret isolation, and explicit UTF-8 decoding.
- **Minimize to System Tray on Desktop**: Added a "Minimize to system tray on close" option on Windows and macOS (enabled by default) so DearFriend can stay online in the background for IM channels, with tray actions to restore or quit.
- **Single-Instance Desktop Guard**: Prevented duplicate desktop instances on Windows and macOS by detecting an already running window and bringing it to the foreground.

## 1.3.1

### 中文更新日志
- **修复桌面端无边框窗口无法拖动**：修正 `DesktopWindowDragBar` 背景装饰拦截点击测试导致标题栏无法拖动和双击最大化的问题，同步修复主界面、记忆、角色编辑和设置四个页面的顶部栏，同时保留导航与按钮零延迟点击体验。
- **新增记住上次窗口位置与状态**：Windows 与 macOS 桌面端现在会在拖动、调整尺寸、最大化切换及关闭时自动记住窗口位置与大小，下次打开直接恢复到上次所在位置，零闪跳并自动适配多显示器、不同 DPI 缩放及外接屏断开后的可见区保护。

### English Release Notes
- **Fixed Frameless Desktop Window Dragging**: Resolved a hit-testing regression where the masthead background decoration intercepted pointer events above `DesktopWindowDragBar`, restoring smooth window dragging and double-click maximize/restore across the Home, Memory, Persona Editor, and Settings headers while keeping instant zero-delay tab and button clicks.
- **Remember Last Window Position & State**: Added native desktop window placement persistence on Windows and macOS so reopening the app restores your previous window position, size, and maximized state without startup jump, including multi-monitor, per-monitor DPI, and off-screen recovery safeguards.

## 1.3.0

### 中文更新日志
- **全新设置「关于」页面与版本检查**：新增应用信息与版本号卡片、基于 GitHub Releases API 的一键检查更新（支持语义化版本比对与更新说明弹窗）、可折叠暖色 GitHub Star 引导条以及开源仓库与发行版入口（支持一键复制和浏览器直达）；同步修复设置页左侧目录长列表跳转失效并新增滚动联动高亮。
- **上下文扩容与分段滑动压缩**：扩展上下文消息条数与 Token 预算上限，新增自动滑动压缩机制，在超长对话中自动将早期原文压成可查看、可编辑的剧情摘要片段（本地原始聊天记录始终完整保留），并支持为后台压缩与记忆提炼单独指定快速小模型。
- **无边框桌面标题栏与界面动效精修**：Windows / macOS 桌面端升级为自定义无边框刊头与品牌 Logo，人设头像统一为带描边圆形呈现并平滑迁移老版默认预设至「大肥鱼」；重做页签平滑淡入过渡、导航滑块动效、记忆页水波背景与输入框聚焦光环，消除切页残留与点击延迟，确保亮暗换肤全局同步。
- **稳定性、签名与移动端体验修复**：修复编辑人设保存时可能误清聊天记录的问题并强化自动记忆提炼；统一 Android Release 正式签名配置以支持无损覆盖升级；修复移动端文本选中工具栏异常与顶栏标题截断问题。

### English Release Notes
- **Settings About Section & Update Checker**: Added an About section with an app version card, one-click GitHub Releases update checks (with semver comparison and release-notes modal), a dismissible warm GitHub Star banner, and quick links to the repository and releases (with one-click copy); also fixed Settings sidebar directory navigation and added scroll-spy highlighting.
- **Expanded Context & Sliding-Window Compression**: Increased context message and token budget limits with automatic rolling compression that summarizes older turns into editable story chunks while keeping full local chat history intact, plus an optional dedicated fast model for background compression and memory distillation.
- **Frameless Desktop Title Bar & Motion Polish**: Introduced custom frameless Windows/macOS title bars with brand logo, refined circular persona avatars with smooth legacy default migration to "Da Fei Yu", and polished tab transitions, sliding nav indicator, animated memory backdrop waves, composer focus rings, and synchronized light/dark theme switching.
- **Reliability, Signing & Mobile Fixes**: Fixed persona upsert edge cases that could clear chat history and strengthened auto-memory extraction; standardized Android release signing for seamless in-place upgrades; resolved mobile text-selection toolbar errors and masthead title truncation.

## 1.2.1

### 中文更新日志
- **全新默认预设角色「大肥鱼」**：将原默认预设朋友「林深」替换为性格鲜明、嘴硬心软的蓝色小鲸鱼娘「大肥鱼」，并配套内置高清正面头像资源。
- **内置静态头像支持**：头像组件新增对打包内嵌 `assets/` 图片的支持，优化头像加载与显示表现。
- **全新中英双语文档与预览**：全面重写 `README.md` 使用指南，新增全英文文档 `README.en.md`，补充对话、朋友与设置界面实拍预览图及圆角 PNG 应用 Logo。

### English Release Notes
- **New Default Persona "Da Fei Yu" (大肥鱼)**: Replaced the previous default preset ("Lin Shen") with **Da Fei Yu**, a charming blue whale-girl companion featuring a distinct personality and a bundled front-facing portrait avatar.
- **Bundled Asset Avatar Support**: Added native support for rendering bundled `assets/` avatar images alongside local files and warm emoji badges.
- **Revamped Bilingual Docs & Previews**: Rewrote the user guide in `README.md`, added a full English guide in `README.en.md`, and included rounded-corner PNG branding plus real screenshots of the Chat, Friends, and Settings views.

## 1.2.0

### 全新社论暖纸风界面重写
- **Clade 风格视觉重构**：全面引入暖米白羊皮纸浅色与温润炭黑暗色双主题、赤陶珊瑚主强调色、衬线标题/无衬线正文/等宽元信息三套排版层级以及极细描边同心圆角体系。
- **多工作区与快捷命令面板**：桌面端升级为 `52px` 顶部刊头与 `对话 / 朋友 / 记忆 / 设置` 四大工作区切换，新增朋友卡片画廊、双栏设置目录与 `Ctrl+K` / `⌘+K` 模糊搜索命令面板；移动端自动适配紧凑顶栏、底栏与侧滑朋友抽屉。
- **纯净对话画布与聊天组件**：重构暖纸描边气泡、等宽时间戳分隔线、带焦点光晕环的输入框及毛玻璃弹窗，移除多余背景干扰，聚焦阅读与交流本身。

### 多语言支持
- **三语实时切换**：设置页新增界面语言选项，支持 **简体中文**、**繁體中文** 与 **English** 即时切换并持久化保存，覆盖全应用页面、弹窗与日期格式。

### macOS 全平台适配与构建
- **新增 macOS 桌面端（Universal）**：补齐 macOS 原生 Runner 工程、全尺寸应用图标、网络与文件沙盒权限、登录钥匙串兼容配置及原生字体/快捷键适配。
- **直出 Universal DMG 镜像**：全平台发版工作流与单平台打包工作流均已支持编译同时兼容 Apple Silicon 与 Intel 的 `DearFriend-1.2.0-macos-universal.dmg`。

## 1.1.1

### 视觉与图标升级
- **全新定制应用图标**：替换为融合二次元暖系角色、小蓝鲸与暖橙星芒元素的专属图标，延续应用温润极简的视觉风格。
- **双端完整适配**：同步更新 Windows 桌面端多分辨率圆角 `.ico`（16px～256px）及安装包图标，并补全 Android 全密度桌面图标与 Android 8+ 自适应图标（优化圆形与超椭圆裁切安全区，边缘柔和过渡不裁切主体）。

## 1.1.0

### 安全加固
- **API Key 安全隔离存储**：新增操作系统原生密钥库存储层（Android 端使用 Android KeyStore RSA-OAEP + AES-GCM 加密，Windows 端使用系统 DPAPI 加密），SQLite 本地数据库不再保存明文 API Key。
- **旧版数据无痛迁移**：从旧版本升级后首次启动时，自动将原有明文 Key 迁入系统安全密钥库并立即擦除数据库原列。
- **禁用 Android 自动备份**：关闭 `allowBackup` 与 `fullBackupContent`，并配置 Android 12+ 数据提取排除规则，防止本地聊天记录与配置被系统云备份同步。

### 体验与界面优化
- **Windows 端微软雅黑字体**：Windows 桌面端默认启用 `Microsoft YaHei UI`（搭配 `Microsoft YaHei` / `Segoe UI Emoji` 回退链），代码块使用 `Consolas` 并对中文注释回退微软雅黑，彻底改善中英文混排显示。
- **菜单视觉细节修复**：移除右上角更多菜单中突兀的黑色分割线，并统一优化全局弹出菜单与分割线的温润圆角配色。
- **DeepSeek 默认模型更新**：将 DeepSeek 快捷预设和默认模型提示从 `deepseek-chat` 更新为 `deepseek-flash`。

### 品牌与分发升级
- **正式更名为 DearFriend**：同步更新应用内界面标题、Windows 安装程序与窗口标题、Android 桌面名称与包名及备份文件名。
- **直出安装文件**：Windows 直接提供单文件安装程序（`windows-x64-setup.exe`），Android 同时提供 `arm64-v8a`、`armeabi-v7a`、`x86_64` 三个独立架构 APK，无需解压压缩包即可直接下载安装。

## 1.0.0

- 首个正式版本发布：支持跨平台（Windows 桌面端 + Android）极简温润风纯聊天体验、OpenAI 兼容多 API 管理、拟人化分段气泡与流式双模式、多朋友人设管理、透明长期记忆库与 JSON 本地导入导出。
