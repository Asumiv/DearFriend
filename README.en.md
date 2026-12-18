<div align="center">

<img src="docs/images/logo.png" width="140" alt="DearFriend Logo" />

# DearFriend

**A warm, minimalist pure-chat AI companion client**

Available for **Windows** · **macOS (Apple Silicon & Intel)** · **Android** · **iOS (15.0+)**

Multi-Protocol BYOK · Two-Way Humanized Pacing · Multimodal Vision · Transparent Memory · External IM Channels · E2EE Cloud Sync

[Download & Install](#1-download--install) · [Quick Start](#2-quick-start-in-3-steps) · [User Guide](#3-user-guide) · [Shortcuts](#4-shortcuts--tips) · [FAQ](#6-faq) · [Build from Source](#7-developer-guide-local-run--packaging)

[简体中文](README.md) · **English**

</div>

---

## Preview

### Chat Workspace
A calm, distraction-free chat canvas. Switch friends or inspect your active API on the left, toggle **Humanized** reply pacing or attach/paste images from the composer, and jump straight to the active friend's memory bank, context compression, or persona editor from the top-right bar.

![Chat Workspace Preview](docs/images/preview-chat.jpg)

### Memory & Context Compression
Every friend has an isolated, fully transparent memory bank: automatically or manually compress long threads into editable story chunks by time range, inspect and refine the rolling conversation summary, and manage or distill itemized memories by category.

![Memory Workspace Preview](docs/images/preview-memory.jpg)

### Settings & API Configuration
Manage OpenAI / Anthropic / Gemini API providers, external IM channels, Warm Paper Light and Warm Charcoal Dark themes, display languages, chat pacing & memory distillation, OneDrive / WebDAV E2EE cloud sync, and app updates all in one place.

![Settings Preview](docs/images/preview-settings.jpg)

---

## Key Features

- **Warm, clutter-free companionship**: Built for natural conversations with multimodal image sharing; kept-alive lazy workspace tabs, throttled streaming updates, and SQLite WAL mode keep navigation and long threads silky smooth.
- **Multi-Protocol BYOK**: Native support for **OpenAI-compatible**, **Anthropic Claude (Messages API)**, and **Google Gemini** protocols, with quick presets for **OpenAI, Anthropic, Gemini, DeepSeek, OpenRouter, and SiliconFlow** plus custom relays, model fetching, and connection testing.
- **Two-Way Humanized Pacing & Streaming**: **Humanized** mode breaks replies into natural short bubbles with typing pauses, while **Burst message merging** coalesces rapid consecutive messages you send into a single turn once you pause — or switch back to standard live SSE streaming anytime.
- **Transparent Long-Term Memory & Sliding-Window Compression**: Every friend has an isolated chat history, rolling summary, and itemized memory bank that is fully visible, editable, toggleable, and deletable. Long threads automatically compress older turns into editable story chunks, with an optional dedicated fast model for background compression and memory distillation.
- **Gentle Proactive Check-ins & External IM Channels**: 100% local proactive check-in scheduler with Quiet Hours and anti-double-text rules that naturally references your commitment memories; optionally bind **QQ Official Bot**, **OneBot v11**, or **WeChat ClawBot** so external private chats merge seamlessly into each friend's main history and long-term memory.
- **Cross-Device Cloud Sync (Optional E2EE) & Local-First Storage**: Data always lives locally in SQLite and your OS credential vault. Sync conversations, memories, images, and custom avatars across devices via your own **OneDrive (AppFolder)** or **WebDAV** (Jianguoyun, Nextcloud, Alist, or custom NAS) with optional **AES-256-GCM end-to-end encryption** and 5-version cloud rollback, or export/import local JSON backups anytime.
- **Multilingual, Synced Themes & Desktop Polish**: Instant switching between **Simplified Chinese / Traditional Chinese / English** and **Light / Dark / System** themes; frameless desktop title bar with remembered window placement, minimize-to-tray background mode, single-instance guard, and automatic update checks.

---

## 1. Download & Install

Download the installer for your platform from the [GitHub Releases page](https://github.com/Asumiv/DearFriend/releases):

| Platform | Download File | Installation Notes |
| :--- | :--- | :--- |
| **Windows** | `DearFriend-<version>-windows-x64-setup.exe`<br>`DearFriend-<version>-windows-x64.zip` | Double-click the installer to run setup, or unzip the portable archive and launch `DearFriend.exe` directly |
| **macOS** | `DearFriend-<version>-macos-universal.dmg` | Universal build for both Apple Silicon (M-series) and Intel Macs; open the DMG and drag `DearFriend.app` into **Applications** |
| **Android** | `DearFriend-<version>-arm64-v8a.apk` | Use `arm64-v8a` for almost all modern Android phones (`armeabi-v7a` for older 32-bit devices, `x86_64` for emulators) |
| **iOS** | `DearFriend-<version>-ios-unsigned.ipa` | Unsigned IPA (iOS 15.0+); sideload via AltStore, SideStore, TrollStore, or sign with Xcode |

> **First-launch note on macOS**: Because the app is not notarized by Apple, macOS may warn about an unverified developer on first launch. Open **Finder → Applications**, **right-click `DearFriend.app` → Open**, or run once in Terminal:
> ```bash
> xattr -cr /Applications/DearFriend.app
> ```

---

## 2. Quick Start in 3 Steps

DearFriend uses a Bring Your Own Key (BYOK) model with no official account or subscription required. Follow these three steps to start chatting:

### Step 1: Add Your API Provider
1. Open DearFriend and click **Settings** in the top navigation bar.
2. Under **API Providers**, click **+ Add provider** (or the dashed **Add provider** card).
3. Fill in your provider details:
   - **Protocol & Quick Presets**: Choose **OpenAI-compatible**, **Anthropic**, or **Google Gemini** — or click `OpenAI`, `Anthropic`, `Gemini`, `DeepSeek`, `OpenRouter`, or `SiliconFlow` to auto-fill the endpoint and recommended model.
   - **Custom relays**: Enter your provider's `Base URL` (`https://` or local `http://` — paths are normalized automatically for the selected protocol).
   - **API Key**: Paste your key (click the eye icon on the right to verify it).
   - **Model ID**: Click **Fetch** next to the input box to load available models and pick from the dropdown, or type a model ID manually.
4. Click **Test connection** at the bottom-left to confirm everything works, then click **Save provider**.

> Tip: You can configure multiple API providers. Click any provider card to set it as the global **Default**, bind a specific provider to an individual friend in the persona editor, or assign a dedicated fast model for background compression and memory distillation under **Chat & Memory**.

### Step 2: Choose or Create a Friend
- DearFriend comes with two ready-to-chat starter friends out of the box (**Da Fei Yu / 大肥鱼**, a warm-hearted blue whale-girl with playful banter, and **Su Xia / 苏夏**, an imaginative chat buddy) — just pick one from the left sidebar to begin.
- To create your own companion, go to **Friends** → **+ New friend**, where you can customize:
  - **Avatar & identity**: Upload a local image or pick an emoji with a warm background color, plus a name and short tagline.
  - **Your nickname & opening greeting**: Set what they call you and the first message they send when starting fresh.
  - **Personality & Style (System Prompt)**: Describe their personality, tone, background, or relationship with you in plain language.
  - **Pacing, API routing & proactive check-ins**: Bind a dedicated API provider, toggle **Humanized bubble pacing**, tune proactive check-in silence intervals, or link external IM channels.

### Step 3: Start Chatting
Switch back to the **Chat** tab and type (or attach/paste images) in the composer at the bottom to start talking. On mobile, tap the top-left menu button to open the friends drawer.

---

## 3. User Guide

### 1. Chat: Natural, Two-Way Companion Conversations
- **Switch reply pacing (Humanized vs. Streaming)**:
  - Click the **Humanized** / **Streaming** pill at the bottom-left of the input box to toggle anytime.
  - **Humanized**: Each casual reply gets a random target of 1–4 sentences, with typing pauses between bubbles. Long answers, code and lists stay together. Tap **Show now** next to the typing indicator to reveal all remaining bubbles immediately.
  - **Streaming**: Outputs a single live-streamed reply token by token, with instant stop/abort support.
- **Burst message merging**: Enabled by default under **Settings → Chat & Memory** (1.5s pause window, adjustable from 0.5s to 6.0s). Rapid consecutive short messages appear immediately as separate bubbles and coalesce into a single turn once you pause, with a **Reply now** shortcut if you don't want to wait.
- **Image sharing & multimodal vision**: Attach up to 4 images per message (JPG / PNG / WebP / GIF) via the composer button, or paste screenshots and copied images directly with `Ctrl+V` / `⌘+V` on Windows and macOS. Images are downscaled and stored locally with responsive bubble grids and a fullscreen zoomable lightbox, while older images automatically degrade to lightweight placeholders to keep token usage lean.
- **Message actions**: Hover over a message bubble on desktop (or long-press on mobile) to **Copy message**, **Regenerate reply** (for the latest assistant turn), or **Delete message**.
- **Top bar shortcuts**: Check context usage and trigger compression, jump directly to the friend's **Memory** bank, open **Edit persona**, or access **More actions** (trigger a proactive check-in or clear chat history).

### 2. Memory & Sliding-Window Context Compression
Open the **Memory** tab to inspect everything the active friend remembers about you — completely transparent and under your control:
- **Compressed Context History**: When a long conversation approaches your token budget, older turns are automatically summarized into editable story chunks while keeping the full local chat log intact. You can trigger compression manually, edit any chunk, or reset compression anytime.
- **Conversation Summary**: A concise rolling recap of recent conversations that you can manually edit or refine.
- **Itemized Long-Term Memories**: Organized into five categories (**Preferences**, **Experiences**, **Relationships**, **Promises**, **Other**) with category filtering. Add, edit, delete, or individually toggle any memory, or click **Distill recent chat** on demand.
- **Background silent distillation**: Under **Settings → Chat & Memory**, toggle automatic background distillation, adjust the turn interval, and optionally pick a dedicated fast model for background compression and memory tasks.

### 3. Proactive Check-ins & External IM Channels
- **Gentle Proactive Check-ins**: Configure global Quiet Hours (default `23:00–08:00`) under **Settings → Chat & Memory**, and customize each friend's silence interval (4h to 3d) or send a test greeting in the Persona Editor. Scheduled 100% locally with strict anti-double-text rules, naturally referencing active commitment memories and notifying via desktop tray notifications, sidebar unread badges, or bound IM channels.
- **External IM Channels (QQ Official / OneBot v11 / WeChat ClawBot)**: Go to **Settings → External IM Channels** to bind companions to external messaging platforms:
  - Supports native **QQ Official Bot** WebSocket gateway, **OneBot v11** (e.g. NapCatQQ, including inbound vision images and whitelist safeguards), and **WeChat ClawBot** (built-in QR sign-in, iLink long-polling, and native typing indicators).
  - External private chats merge directly into the companion's main chat history and long-term memory with rate-limited pacing, automatic disable after consecutive failures, and OS keychain credential isolation.
  - **QQ group memories**. With group @mentions enabled, QQ Official Bot and OneBot keep recent context and memories separate for each persona, channel, group and member. Group replies omit private nicknames and summaries. Select a member in Memory to view, add or distill their memories. Distilling all chats makes separate model requests for recent participants. Older messages without member IDs keep their original scope. Backups and sync include group and member IDs.

### 4. Settings: Themes, Cloud Sync, Local Backup & Desktop Tray
- **Model parameters**: Configure `Temperature`, max output tokens, context message count, and context token budget per API provider.
- **Appearance, Language & Desktop Integration**:
  - Synchronized **System / Light / Dark** themes and instant **简体中文 / 繁體中文 / English** language switching;
  - Windows and macOS support **Minimize to system tray on close** (enabled by default to keep IM channels and check-ins online), remembered window placement, and single-instance launch protection.
- **Cross-Device Cloud Sync (OneDrive & WebDAV + Optional E2EE)**:
  - Under **Settings → Backup & Restore**, connect **OneDrive** (OAuth 2.0 PKCE browser or Device Code sign-in, isolated in AppFolder) or **WebDAV** (presets for Jianguoyun, Nextcloud, Alist, and custom NAS);
  - Supports multi-device sync for chats, memories, images, and custom avatars, automatic conflict merging, 5-version cloud rollback history, silent startup pull, debounced post-chat push, and optional **AES-256-GCM end-to-end encryption** (passphrase stays strictly on your devices).
- **Local JSON Backup & Restore**: Export all personas, chat logs, and memories into a single `.json` file (**API keys excluded by default**; opt-in toggle available), and import with **Merge import** or **Replace all**.
- **Automatic Update Checks**: Silently checks GitHub Releases on startup and every 6 hours while running (with automatic web/Atom fallback under API rate limits), plus manual checking under **Settings → About**.

---

## 4. Shortcuts & Tips

| Shortcut | Platform | Action |
| :--- | :--- | :--- |
| `Ctrl + K` / `⌘ + K` | Windows / macOS | Search messages, friends, memories and images in **Quick Jump**, switch workspaces, compress context, create friends or toggle themes |
| `Ctrl + F` / `⌘ + F` | Windows / macOS | Search the current chat and select a result to jump to the original message |
| `Ctrl + V` / `⌘ + V` | Windows / macOS | Paste screenshots, copied web/chat images, or local image files directly into the chat composer |
| `Enter` | Windows / macOS | Send the message in the composer |
| `Shift + Enter` | Windows / macOS | Insert a newline without sending |

Use the search button at the top to filter by friend and date range. Both dates are included. In **Images**, leave the field empty to browse image messages or enter a keyword to search captions. After opening a result, select **Back to latest** to return to the end of the chat.

---

## 5. Privacy & Data Security

- **Local-first, zero official servers**: All personas, chat logs, images, and memories live locally in SQLite (WAL mode) and your app data folder — no official cloud account or telemetry.
- **OS-level secret storage**: API keys, IM credentials, cloud sync tokens, and E2EE passphrases are never stored in plaintext in SQLite — they are encrypted via your OS native credential vault (Windows DPAPI, macOS Keychain, Android KeyStore, iOS Keychain device-only), with Android auto-backup and iOS iCloud Keychain sync disabled.
- **User-controlled cloud sync**: Cloud sync only activates if you connect your own OneDrive or WebDAV storage. With E2EE enabled, snapshots and media are encrypted with AES-256-GCM inside a background Isolate before leaving your device.
- **Direct API requests**: Chat requests go straight from your device to the API endpoint you configure, with no intermediate relay server.

---

## 6. FAQ

<details>
<summary><strong>1. Why do I get an error or no reply when sending a message?</strong></summary>

Go to **Settings → API Providers**, open your active provider, and click **Test connection**:
- Make sure the selected **API protocol** (OpenAI-compatible / Anthropic / Gemini) matches your provider;
- Verify that your `API Key` is complete and your account has available balance;
- Check that the **Model ID** is valid (using **Fetch** to pick from the list is recommended);
- Make sure your current network can reach the configured `Base URL`.

</details>

<details>
<summary><strong>2. Do I need to include <code>/v1</code> or an exact endpoint path in the Base URL?</strong></summary>

No need to worry about it. Whether you enter a root domain, `/v1`, or a full endpoint URL, DearFriend automatically normalizes the path for your selected protocol (OpenAI-compatible, Anthropic, or Gemini).

</details>

<details>
<summary><strong>3. How do I sync my friends, images, and chat history across desktop and phone?</strong></summary>

You have two options:
- **Automatic Cloud Sync (Recommended)**: Go to **Settings → Backup & Restore → Cloud Sync**, connect your own **OneDrive** or **WebDAV** storage (Jianguoyun, Nextcloud, Alist, or custom NAS), and optionally enable AES-256-GCM end-to-end encryption to sync chats, memories, images, and custom avatars with 5-version rollback history.
- **Offline JSON Migration**: Or go to **Settings → Backup & Restore → Export JSON backup** on one device, transfer the `.json` file, and use **Import JSON backup → Merge import** on the other device.

</details>

<details>
<summary><strong>4. Does clearing chat history erase long-term memories?</strong></summary>

No. Clearing chat history removes the current messages, compressed context chunks, and conversation summary and resets to the opening greeting, while all itemized long-term memories saved in the **Memory** tab remain intact so you can start a fresh conversation without losing shared context.

</details>

---

## 7. Developer Guide (Local Run & Packaging)

<details>
<summary><strong>Expand to view Flutter local build, test, and GitHub Actions packaging instructions</strong></summary>

### Static Analysis & Unit Tests
```bash
flutter pub get
flutter analyze
dart tool/run_checks.dart
```

### Run / Build for Windows Desktop
Requires **Visual Studio 2022** with the **"Desktop development with C++"** workload **including `C++ ATL for latest v143 build tools`**, and the Flutter SDK installed in an ASCII-only path:
```powershell
flutter run -d windows
flutter build windows --release
```
Output is placed in `build/windows/x64/runner/Release/` (`DearFriend.exe`).

### Run / Build for macOS Desktop (Universal: Apple Silicon + Intel)
Requires **Xcode** on macOS (all macOS plugins use Swift Package Manager; no CocoaPods needed):
```bash
flutter run -d macos
flutter build macos --release
```
Output is placed in `build/macos/Build/Products/Release/DearFriend.app`.

### Run / Build Android APK
Requires **Android Studio & Android SDK** with `flutter doctor --android-licenses` completed:
```bash
flutter run -d android
flutter build apk --release
```
Output is placed in `build/app/outputs/flutter-apk/app-release.apk`.

### Run / Build for iOS (iOS 15.0+)
Requires **Xcode** on macOS (all iOS plugins use Swift Package Manager; no CocoaPods needed):
```bash
flutter run -d ios
flutter build ios --release --no-codesign
```
Output is placed in `build/ios/iphoneos/Runner.app` (open `ios/Runner.xcworkspace` in Xcode to configure signing and archive, or run `flutter build ipa`).

### Manual Cloud Packaging (GitHub Actions)
The repository includes `.github/workflows/build.yml` (all platforms) and `.github/workflows/build-single.yml` (single platform); neither triggers automatically on `git push`. To build releases, open the **Actions** tab on GitHub and click **Run workflow** to produce:
- Windows: `DearFriend-<version>-windows-x64-setup.exe` (installer), `DearFriend-<version>-windows-x64.zip` (portable ZIP)
- macOS Universal: `DearFriend-<version>-macos-universal.dmg`
- Android: `DearFriend-<version>-arm64-v8a.apk`, `armeabi-v7a.apk`, `x86_64.apk`
- iOS: `DearFriend-<version>-ios-unsigned.ipa` (unsigned IPA)

</details>

---

## License

Unless otherwise noted, DearFriend's source code that the project has the right to license is available under the [Mozilla Public License 2.0 (MPL-2.0)](./LICENSE).

> This Source Code Form is subject to the terms of the Mozilla Public
> License, v. 2.0. If a copy of the MPL was not distributed with this
> file, You can obtain one at https://mozilla.org/MPL/2.0/.

Third-party dependencies and code remain under their respective licenses. This code license does not grant rights to the DearFriend app icon, branding, or bundled default avatars unless separately licensed.
