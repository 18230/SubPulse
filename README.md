# SubPulse

SubPulse shows live bilingual captions for audio playing on your Mac. Read the transcript above its translation in a floating window while you watch a video or listen to a podcast.

Speech recognition and translation run locally on Apple silicon by default. Once you download the models, you can use SubPulse offline.

[Download the latest release](https://github.com/18230/SubPulse/releases/latest) · [Installation guide in Chinese](安装说明.txt)

## Get started on Mac

1. On an Apple silicon Mac running macOS 14 or later, open the DMG and drag **SubPulse** into Applications.
2. Open **模型管理** (Model Manager) and download the speech and translation models.
3. Choose **开始实时翻译** (Start Live Translation) from the menu bar and allow system audio capture when prompted.

## Optional Android companion

Install the APK on Android 10–16 and connect both devices to the same Wi-Fi network. Your phone discovers the Mac automatically. Match the device code and approve the connection on your Mac.

- **Live captions** — Translate audio playing on your phone and show captions on either screen or both.
- **Dictation** — Hold to record on your phone. Release to send the audio to your Mac. With Accessibility access, SubPulse types the transcript at the cursor.
- **Clipboard** — Share text and images between devices.

<details>
<summary>Build from source</summary>

### macOS

Requires Xcode Command Line Tools, `uv`, and `rsync`.

```sh
./scripts/setup_engine.sh
./scripts/build_app.sh
./scripts/test.sh
```

### Android

Requires JDK 21 and Android SDK 37.

```sh
cd android
./gradlew :app:testDebugUnitTest :app:lintDebug :app:assembleRelease
```

</details>
