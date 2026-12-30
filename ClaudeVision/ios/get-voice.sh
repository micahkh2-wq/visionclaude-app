#!/bin/bash
# Fetches the Kokoro voice model (Apache-2.0) into Kokoro/, which goes into the app.
# Updates leave out its two big files and use the ones already on the phone (Updates.swift). So after a change of model,
# the full app has to be installed once by hand.
set -euo pipefail
cd "$(dirname "$0")"
NAME=kokoro-int8-multi-lang-v1_0
SUM=986f8279096a8feeba7debbb229c9d878cb52caed46ad53279b2a0557bf121d7
curl -fsSL --retry 3 -o /tmp/$NAME.tar.bz2 https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/$NAME.tar.bz2
echo "$SUM  /tmp/$NAME.tar.bz2" | shasum -a 256 -c -
tar -xjf /tmp/$NAME.tar.bz2 -C /tmp
rm -rf Kokoro && mkdir Kokoro
for f in model.int8.onnx voices.bin tokens.txt lexicon-us-en.txt espeak-ng-data; do mv "/tmp/$NAME/$f" Kokoro/; done
du -sh Kokoro
