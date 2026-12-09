#!/bin/bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
if [[ "$(uname -s)" != Darwin ]]; then
  echo 'このビルドは macOS 上で実行してください。' >&2
  exit 1
fi
if ! xcode-select -p >/dev/null 2>&1; then
  echo '先に xcode-select --install を実行してください。' >&2
  exit 1
fi
sdk="$(xcrun --sdk macosx --show-sdk-path)"
app="$PWD/build/Hibiki Ventura.app"
mkdir -p "$app/Contents/MacOS"
/usr/bin/plutil -lint Info.plist
/bin/cp Info.plist "$app/Contents/Info.plist"
xcrun --sdk macosx clang++ -std=c++17 -O2 -Wall -Wextra -fobjc-arc -fblocks \
  -isysroot "$sdk" -mmacosx-version-min=13.0 -arch arm64 -arch x86_64 \
  main.mm Audio.mm -framework AppKit -framework Foundation -framework AVFoundation \
  -framework AudioToolbox -framework CoreAudio -o "$app/Contents/MacOS/Hibiki"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict "$app"
xcrun lipo -verify_arch arm64 x86_64 "$app/Contents/MacOS/Hibiki"
printf '\n作成完了: build/Hibiki Ventura.app\n'
if [[ "${HIBIKI_NO_OPEN:-0}" != "1" ]]; then
  open -R "$app"
fi
