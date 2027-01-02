#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
if [[ scripts/dictation_sounds.swift -nt .build/dictation_sounds.txt ]]; then
  swift scripts/dictation_sounds.swift > .build/dictation_sounds.txt
fi
swiftc -D PIPELINE_TESTS -swift-version 6 -target arm64-apple-macos14.0 -parse-as-library \
  -framework CoreAudio -framework AudioToolbox \
  Sources/SubPulse/{Models,MobileBridge,VoiceInput,DictationExtras,ModelDownload,VoiceDetector,Dictation,DictationText,SpeechPipeline,TranslationKeyStore,SettingsStore,AudioCaptureService,ASRBridge,TranslationService,GlobalHotkeyMonitor,SubtitleCoordinator}.swift \
  Tests/PipelineTests.swift -o .build/PipelineTests
if [[ "${1:-}" == "--demo" && -z "${SUBPULSE_TEST_MODEL:-}" ]]; then
  export SUBPULSE_TEST_MODEL="$(defaults read com.subpulse.mac model 2>/dev/null || true)"
fi
if [[ "${1:-}" == "--fixture" ]]; then
  export SUBPULSE_TEST_RUNTIME="$PWD/.build/download-fixture"
  mkdir -p "$SUBPULSE_TEST_RUNTIME/bin"
  ln -sfn "$PWD/engine/.venv/bin/python" "$SUBPULSE_TEST_RUNTIME/bin/python3.13"
  cp Tests/download_fixture.py "$SUBPULSE_TEST_RUNTIME/model_cache.py"
fi
if [[ "${1:-}" == "--mobile" ]]; then
  export SUBPULSE_PAIRING_DIR="$(mktemp -d "$PWD/.build/mobile-test.XXXXXX")"
  export SUBPULSE_TEST_DEVICE="$(python3 -c 'import secrets; print("v2_"+secrets.token_urlsafe(32))')"
  trap 'python3 -c "import os, shutil; shutil.rmtree(os.environ[\"SUBPULSE_PAIRING_DIR\"])"' EXIT
fi
HF_HUB_OFFLINE=1 .build/PipelineTests "$@"
