#!/bin/bash
# Fetches the ready-made XcodeGen for a GitHub Mac. Homebrew compiles it on Macs with an Intel chip, which takes 7 minutes.
set -euo pipefail
command -v xcodegen >/dev/null && exit 0
SUM=85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
curl -fsSL --retry 3 -o /tmp/xcodegen.zip https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip
echo "$SUM  /tmp/xcodegen.zip" | shasum -a 256 -c -
unzip -qo /tmp/xcodegen.zip -d /tmp
echo /tmp/xcodegen/bin >> "$GITHUB_PATH"
/tmp/xcodegen/bin/xcodegen --version
