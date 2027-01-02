<div align="center">

<img src="docs/screenshots/icon.png" alt="SubPulse" width="84" />

# SubPulse

**Local real-time bilingual captions, voice input, and clipboard sync for macOS & Android.**

Speech recognition (`Qwen3-ASR`) and translation (`Hy-MT2`) run locally on Apple silicon via MLX. Once models are downloaded, live captions and dictation work completely offline.

[**Download for Mac**](https://subpulse.geekicool.com/download/mac) · [**Download Android APK**](https://subpulse.geekicool.com/download/android) · [**Web Companion**](https://subpulse.geekicool.com/m/) · [**Releases**](https://github.com/18230/SubPulse/releases/latest) · [**Website**](https://subpulse.geekicool.com/) · [**简体中文**](README.zh-CN.md) · [**安装说明**](安装说明.txt)

<br />

<img src="docs/screenshots/mac-overlay.png" alt="SubPulse floating bilingual subtitle overlay on macOS" width="820" />

</div>

---

## Highlights

- **Real-time bilingual captions** — Dual-line scrolling keeps the previous finalized translation dimmed above the live sentence so fast speech is easy to finish reading. Hover on Mac or press-and-hold on Android to freeze captions in place (background history keeps updating).
- **Local models, manual downloads** — Choose between Official Hugging Face and `hf-mirror` in **Model Manager**, with clear missing-model prompts on the overlay bar. Models stay cached across app updates.
- **Desktop & phone voice input** — Hold a customizable Mac hotkey (or hold to talk on Android with left-swipe cancel, right-swipe return, and up-swipe hands-free lock). Starting dictation automatically pauses active Mac or phone live translation and resumes when done.
- **Smart dictation polish** — Optional number formatting, filler cleanup, Chinese homophone correction with dev hotwords (clause-by-clause for long sentences, 3 s timeout), one-shot clipboard attachment, and persistent bidirectional **Auto-translate** sync between Mac and phone.
- **Unified overlay & clipboard sync** — Shared 10-item bidirectional clipboard history (text & images). Mac overlay automatically displays incoming clipboard text, image badges, and truncated URLs with a one-click `↗` open arrow, copy button, per-icon hover tooltips, and 4 built-in Chinese font choices (`苹方` / `冬青黑体` / `圆体` / `兰亭黑`).
- **Private LAN pairing** — Auto-discovery over local Wi-Fi with TLS certificate pinning and manual device approval on Mac. No QR codes, no cloud relay, no ADB required.

---

## Screenshots

### macOS App

| Model Manager | Voice Input & Phone Pairing |
| :---: | :---: |
| <img src="docs/screenshots/mac-models.png" alt="macOS Model Manager" width="420" /> | <img src="docs/screenshots/mac-voice-mobile.png" alt="macOS Voice Input and Phone Pairing" width="420" /> |
| **Engine & Audio** | **Overlay Appearance** |
| <img src="docs/screenshots/mac-engine.png" alt="macOS Engine and Audio" width="420" /> | <img src="docs/screenshots/mac-appearance.png" alt="macOS Overlay Appearance" width="420" /> |

<sub>LAN IP addresses and paired device IDs are pixelated for privacy.</sub>

### Android Companion

<div align="center">
<table>
  <tr>
    <td align="center"><img src="docs/screenshots/android-live.png" alt="Android Live Translation" width="210" /><br /><sub><b>Live Translation</b></sub></td>
    <td align="center"><img src="docs/screenshots/android-voice.png" alt="Android Voice Input" width="210" /><br /><sub><b>Voice Input</b></sub></td>
    <td align="center"><img src="docs/screenshots/android-voice-recording.png" alt="Android Hold-to-Talk Gesture Rail" width="210" /><br /><sub><b>Hold-to-Talk Gestures</b></sub></td>
    <td align="center"><img src="docs/screenshots/android-clipboard.png" alt="Android Shared Clipboard" width="210" /><br /><sub><b>Shared Clipboard</b></sub></td>
  </tr>
</table>
<sub>LAN IP addresses and personal clipboard items are pixelated for privacy.</sub>
</div>

---

## Quick Start

### macOS (Apple silicon, macOS 14+)

1. Download the latest DMG and drag **SubPulse** into **Applications**.
   *(Builds are locally self-signed and not Apple-notarized; verify SHA-256 from the release notes on first launch.)*
2. Open **模型管理 (Model Manager)**, pick a download source (Official / mirror), and download one ASR model plus one translation model.
3. Choose **开始实时翻译 (Start Live Translation)** from the menu bar and grant **Screen & System Audio Recording** when prompted.
4. *(Optional)* Grant **Accessibility** access so voice input can type directly at the cursor.

### Android (Android 10–16)

1. Install the latest APK and connect both devices to the same Wi-Fi network.
2. Enable **手机服务 (Phone Service)** on your Mac. The phone discovers your Mac automatically—match the device code and click **允许 (Allow)** on Mac.
3. Desktop captions stay on your Mac; phone captions stay on your phone. Voice input and clipboard sync work seamlessly across both.

### Web Companion (iPhone / Any Phone Browser)

No App Store install, no certificate, no QR code: open [**subpulse.geekicool.com/m/**](https://subpulse.geekicool.com/m/) on the same Wi-Fi as your Mac for voice input and bidirectional clipboard sync over a direct **LAN-only WebRTC DataChannel** (zero TURN relay—audio and clipboard never pass through public servers). Approve the device once on Mac under **语音与手机** (labeled **网页**).

Open **电脑与隐私** to switch Macs or manage clipboard history. Browser history is off by default. Clearing it only affects the current browser. Reconnecting can sync recent items from the Mac again. For image transfers and delivery confirmations, update the Mac app to v0.9.18 or later.

> For detailed Chinese setup notes and gesture instructions, see [安装说明.txt](安装说明.txt).

---

<details>
<summary><b>Build from source</b></summary>

### macOS

Requires Xcode Command Line Tools, `uv`, and `rsync`.

```sh
./scripts/setup_engine.sh
./scripts/build_app.sh
./scripts/test.sh --mobile --routes
```

### Android

Requires JDK 21 and Android SDK 37.

```sh
cd android
./gradlew :app:testDebugUnitTest :app:lintDebug :app:assembleRelease
```

</details>
