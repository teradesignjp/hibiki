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
if [[ ! -f "$sdk/System/Library/Frameworks/CoreAudio.framework/Headers/AudioHardwareTapping.h" ]]; then
  echo 'AudioHardwareTapping.h がありません。macOS 14.4 以降の SDK を含む Xcode またはコマンドラインツールを選んでください。' >&2
  exit 1
fi
app="$PWD/build/Hibiki.app"
mkdir -p "$app/Contents/MacOS"
/usr/bin/plutil -lint Info.plist
/bin/cp Info.plist "$app/Contents/Info.plist"
xcrun --sdk macosx clang++ -std=c++17 -O2 -Wall -Wextra -fobjc-arc \
  -isysroot "$sdk" -mmacosx-version-min=14.4 \
  main.mm Audio.mm -framework AppKit -framework Foundation -framework CoreAudio \
  -o "$app/Contents/MacOS/Hibiki"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict "$app"
printf '\n作成完了: build/Hibiki.app\n起動: open build/Hibiki.app\n'
