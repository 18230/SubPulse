#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build/stress
(cd engine/webrtc_bridge && go build -o ../../.build/stress/bridge .)
swiftc -D PIPELINE_TESTS -swift-version 6 -parse-as-library -target arm64-apple-macos14.0 \
  -framework CoreAudio -framework AudioToolbox Sources/SubPulse/{Models,MobileBridge,VoiceInput,DictationExtras,ModelDownload,VoiceDetector,Dictation,DictationText,SpeechPipeline,TranslationKeyStore,SettingsStore,AudioCaptureService,ASRBridge,TranslationService,GlobalHotkeyMonitor,SubtitleCoordinator}.swift \
  Tests/WebBridgeHarness.swift -o .build/stress/harness
