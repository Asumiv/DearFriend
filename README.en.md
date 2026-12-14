<div align="center">

<img src="docs/images/logo.png" width="140" alt="DearFriend Logo" />

# DearFriend

**A warm, minimalist pure-chat AI companion client**

Available for **Windows** · **macOS (Apple Silicon & Intel)** · **Android** · **iOS (15.0+)**

Bring Your Own API (BYOK) · Humanized Bubble Pacing · Transparent Long-Term Memory · 100% Local Storage

[Download & Install](#1-download--install) · [Quick Start](#2-quick-start-in-3-steps) · [User Guide](#3-user-guide) · [Shortcuts](#4-shortcuts--tips) · [FAQ](#6-faq) · [Build from Source](#7-developer-guide-local-run--packaging)

[简体中文](README.md) · **English**

</div>

---

## Preview

### Chat Workspace
A calm, distraction-free chat canvas. Switch friends or inspect your active API on the left, toggle **Humanized** reply pacing at the bottom-left of the composer, and jump straight to the active friend's memory bank or persona editor from the top-right bar.

![Chat Workspace Preview](docs/images/preview-chat.png)

### Friends Gallery
Every friend has an independent personality, avatar, reply rhythm, bound model, and isolated long-term memory bank. Create new companions or switch between them anytime.

![Friends Gallery Preview](docs/images/preview-friends.png)

### Settings & API Configuration
Manage OpenAI-compatible API providers, switch between Warm Paper Light and Warm Charcoal Dark themes, change display languages, configure automatic memory distillation, and export/import local JSON backups all in one place.

![Settings Preview](docs/images/preview-settings.jpg)

---

## Key Features

- **Pure chat, zero clutter**: Focused strictly on natural, warm text conversations — no bloated plugins, tool calls, or noisy popups.
- **Bring Your Own API (BYOK)**: Works with any OpenAI-compatible API (built-in presets for **OpenAI, DeepSeek, OpenRouter, and SiliconFlow**, plus custom relays), with one-click model fetching and connection testing.
- **Humanized Pacing & Streaming Modes**: Turn on **Humanized** mode to receive replies broken into short, natural chat bubbles with typing pauses — or toggle back to standard live SSE streaming anytime.
- **Multiple Friends with Isolated Memory**: Create as many companions as you like. Each friend maintains its own chat history, conversation summary, and long-term memory bank — fully visible, editable, toggleable, and deletable.
- **Multilingual & Light/Dark Themes**: Switch instantly between **Simplified Chinese / Traditional Chinese / English**, and choose **Light / Dark / System** themes.
- **Local-First & Privacy-Focused**: All conversations and memories stay on your device, API keys are stored in your OS native credential vault, and JSON backup/restore makes cross-device migration effortless.

---

## 1. Download & Install

Download the installer for your platform from the [GitHub Releases page](https://github.com/Asumiv/DearFriend/releases):

| Platform | Download File | Installation Notes |
| :--- | :--- | :--- |
| **Windows** | `DearFriend-<version>-windows-x64-setup.exe` | Double-click the installer and follow the setup wizard |
| **macOS** | `DearFriend-<version>-macos-universal.dmg` | Universal build for both Apple Silicon (M-series) and Intel Macs; open the DMG and drag `DearFriend.app` into **Applications** |
| **Android** | `DearFriend-<version>-arm64-v8a.apk` | Use `arm64-v8a` for almost all modern Android phones (`armeabi-v7a` for older 32-bit devices, `x86_64` for emulators) |
| **iOS** | `DearFriend-<version>-ios-unsigned.ipa` | Unsigned IPA (iOS 15.0+); sideload via AltStore, SideStore, TrollStore, or sign with Xcode |

> **First-launch note on macOS**: Because the app is not notarized by Apple, macOS may warn about an unverified developer on first launch. Open **Finder → Applications**, **right-click `DearFriend.app` → Open**, or run once in Terminal:
> ```bash
> xattr -cr /Applications/DearFriend.app
> ```

---

## 2. Quick Start in 3 Steps

DearFriend uses a Bring Your Own Key (BYOK) model with no account or subscription required. Follow these three steps to start chatting:

### Step 1: Add Your API Provider
1. Open DearFriend and click **Settings** in the top navigation bar.
2. Under **API Providers**, click **+ Add provider** (or the dashed **Add provider** card).
3. Fill in your provider details:
   - **Quick presets**: Click `OpenAI`, `DeepSeek`, `OpenRouter`, or `SiliconFlow` at the top to auto-fill the endpoint and recommended model.
   - **Custom relays**: Enter your provider's `Base URL` (both `https://your-domain` and `https://your-domain/v1` work — DearFriend normalizes the path automatically).
   - **API Key**: Paste your key (click the eye icon on the right to verify it).
   - **Model ID**: Click **Fetch** next to the input box to load available models and pick from the dropdown, or type a model ID manually.
4. Click **Test connection** at the bottom-left to confirm everything works, then click **Save provider**.

> Tip: You can configure multiple API providers. Click any provider card to set it as the global **Default**, or bind a specific provider to an individual friend in the persona editor.

### Step 2: Choose or Create a Friend
- DearFriend comes with two ready-to-chat starter friends out of the box (a calm, thoughtful listener and a creative, playful chat buddy) — just pick one from the left sidebar to begin.
- To create your own companion, go to **Friends** → **+ New friend**, where you can customize:
  - **Avatar & identity**: Upload a local image or pick an emoji with a warm background color, plus a name and short tagline.
  - **Your nickname & opening greeting**: Set what they call you and the first message they send when starting fresh.
  - **Personality & Style (System Prompt)**: Describe their personality, tone, background, or relationship with you in plain language.
  - **Pacing & API routing**: Optionally bind a specific API provider and choose whether **Humanized bubble pacing** is on by default.

### Step 3: Start Chatting
Switch back to the **Chat** tab and type in the composer at the bottom to start talking. On mobile, tap the top-left menu button to open the friends drawer.

---

## 3. User Guide

### 1. Chat: Natural, Human-Like Conversations
- **Switch reply pacing (Humanized vs. Streaming)**:
  - Click the **Humanized** / **Streaming** pill at the bottom-left of the input box to toggle anytime.
  - **Humanized**: Splits replies into multiple short bubbles sent sequentially with natural typing pauses. In a hurry? Tap **Show now** next to the typing indicator to reveal all remaining bubbles immediately.
  - **Streaming**: Outputs a single live-streamed reply token by token via SSE.
- **Message actions**:
  - Hover over a message bubble on desktop (or long-press on mobile) to **Copy message**, **Regenerate reply** (for the latest assistant turn), or **Delete message**.
- **Top bar shortcuts**:
  - The top-right area of the chat view shows the active friend's memory count (click to jump to **Memory**), an **Edit persona** button, and **More actions** (including **Clear chat history**).

### 2. Memory: Transparent, Controllable Long-Term Memory
Open the **Memory** tab to inspect everything the active friend remembers about you — completely transparent and under your control:
- **Conversation Summary**: A concise recap of earlier conversations that you can manually edit or refine anytime.
- **Itemized Long-Term Memories**: Organized into five categories (**Preferences**, **Experiences**, **Relationships**, **Promises**, **Other**) with category filtering. You can:
  - **Add, edit, or delete** any memory manually;
  - **Toggle individual items on/off** (disabled memories stay saved but won't be sent to the model);
  - Click **Distill recent chat** to extract new memories from recent messages on demand.
- **Background silent distillation**: Go to **Settings → Long-Term Memory** to enable automatic background distillation and choose an interval between **every 4 and 30 turns**.

### 3. Settings: Fine-Tuning, Themes & Cross-Device Migration
- **Model parameters**: When editing an API provider, you can tune:
  - `Temperature` (`0.0` – `1.5`): Lower values produce steadier replies; higher values feel more expressive and creative (default `0.85`).
  - **Context messages** (`6` – `80` msgs): Controls how many recent messages are sent with each turn, balancing continuity and token cost (default `30`).
- **Appearance & Language**:
  - Under **Settings → Appearance**, pick **System / Light / Dark**, or toggle light/dark directly from the moon/sun button in the top-right header.
  - Under **Settings → Language**, switch between **简体中文 / 繁體中文 / English** with instant effect.
- **Local Backup & Migration**:
  - Under **Settings → Local Backup**, click **Export JSON backup** to save all personas, chat histories, and memories into a single `.json` file (**API keys are excluded by default** for safety; you can opt in via the toggle in the dialog).
  - On another device, click **Import JSON backup** and choose **Merge import** (keeps existing data and merges by ID) or **Replace all** (wipes current data and restores from backup).

---

## 4. Shortcuts & Tips

| Shortcut | Platform | Action |
| :--- | :--- | :--- |
| `Ctrl + K` / `⌘ + K` | Windows / macOS | Open the **Quick Jump Command Palette** to fuzzy-search friends, switch workspaces, create a new friend, or toggle themes |
| `Enter` | Windows / macOS | Send the message in the composer |
| `Shift + Enter` | Windows / macOS | Insert a newline without sending |

---

## 5. Privacy & Data Security

- **100% local storage**: All personas, chat logs, and memories live strictly in a local SQLite database with no cloud account or telemetry.
- **OS-level secret storage**: API keys are never stored in plaintext in SQLite — they are encrypted via your OS native credential vault (Windows DPAPI, macOS Keychain, Android KeyStore, iOS Keychain device-only), with Android cloud auto-backup and iOS iCloud Keychain sync disabled.
- **Direct API requests**: Chat requests are sent directly from your device to the API endpoint you configure, with no intermediate server.

---

## 6. FAQ

<details>
<summary><strong>1. Why do I get an error or no reply when sending a message?</strong></summary>

Go to **Settings → API Providers**, open your active provider, and click **Test connection**:
- Verify that your `API Key` is complete and your account has available balance;
- Check that the **Model ID** is valid (using **Fetch** to pick from the list is recommended);
- Make sure your current network can reach the configured `Base URL`.

</details>

<details>
<summary><strong>2. Do I need to include <code>/v1</code> or <code>/chat/completions</code> in the Base URL?</strong></summary>

No need to worry about it. Whether you enter `https://api.deepseek.com`, `https://api.deepseek.com/v1`, or the full completions URL, DearFriend automatically normalizes it to the standard OpenAI-compatible path.

</details>

<details>
<summary><strong>3. How do I sync my friends and chat history from desktop to phone?</strong></summary>

Since DearFriend is a purely local client with no cloud sync server, go to **Settings → Local Backup → Export JSON backup** on your computer, transfer the `.json` file to your phone, and use **Settings → Local Backup → Import JSON backup** (choose **Merge import**) to migrate cleanly.

</details>

<details>
<summary><strong>4. Does clearing chat history erase long-term memories?</strong></summary>

No. Clearing chat history removes the current messages and conversation summary and resets to the opening greeting, while all itemized long-term memories saved in the **Memory** tab remain intact so you can start a fresh conversation without losing shared context.

</details>

---

## 7. Developer Guide (Local Run & Packaging)

<details>
<summary><strong>Expand to view Flutter local build, test, and GitHub Actions packaging instructions</strong></summary>

### Static Analysis & Unit Tests
```bash
flutter pub get
flutter analyze
flutter test
```

### Run / Build for Windows Desktop
Requires **Visual Studio 2022** with the **"Desktop development with C++"** workload:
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
```powershell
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
- Windows: `DearFriend-<version>-windows-x64-setup.exe`
- macOS Universal: `DearFriend-<version>-macos-universal.dmg`
- Android: `DearFriend-<version>-arm64-v8a.apk`, `armeabi-v7a.apk`, `x86_64.apk`
- iOS: `DearFriend-<version>-ios-unsigned.ipa` (unsigned IPA)

</details>
