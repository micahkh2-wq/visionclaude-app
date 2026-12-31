#!/bin/bash
# Prints a code for the tests of one part (app, voice or watch). It changes when something those tests cover changes: the
# code, the files, the project's settings, how it is tested, or Xcode. A build skips the tests that already passed with
# the same code.
#
#   bash test-version.sh app|voice|watch
#
# For the voice, code in Services and Models that has to do with sound counts by itself. Name anything else it needs here.
set -euo pipefail
cd "$(dirname "$0")"
files() {
  case $1 in
    app) find ClaudeVision ClaudeVisionTests -type f ! -name VoiceTests.swift ! -path '*/Downloaded/*'; echo get-voice.sh ;;
    voice)
      grep -rlE 'SherpaOnnx|AVAudio|AVSpeech|SFSpeech|PhoneVoice|VoiceFiles|EngineFiles' ClaudeVision/Services ClaudeVision/Models
      printf '%s\n' ClaudeVision/Models/ClaudeConfig.swift ClaudeVision/Services/VoiceCommands.swift get-voice.sh \
        ClaudeVision/Info.plist ClaudeVision/Simulator.entitlements ClaudeVisionTests/VoiceTests.swift ;;
    watch)
      find VisionClaudeWatch VisionClaudeWatchTests -type f
      printf '%s\n' ClaudeVision/Services/Cloud.swift ClaudeVision/Services/KeyStore.swift ;; # the watch app has these too
    *) echo "app, voice or watch?" >&2; exit 1 ;;
  esac
  printf '%s\n' project.yml test-version.sh ../../.github/workflows/build-ios.yml
}
LIST=$(files "$1")
LIST=$(LC_ALL=C sort -u <<<"$LIST")
SUMS=$(tr '\n' '\0' <<<"$LIST" | xargs -0 shasum -a 256)
XCODE=$(xcodebuild -version)
printf '%s\n' "$1" "$SUMS" "$XCODE" | shasum -a 256 | cut -c1-40
