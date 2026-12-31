#!/usr/bin/env bash
# Requires the macOS SDK. Builds and tests in the workspace; never installs,
# starts the input method, selects a source, or sends events to other apps.
set -euo pipefail
cd "$(dirname "$0")/../.."
destination=build/EmojiInput/Standalone
identity="Developer ID Application"
arch_flags=()
if [[ $# == 4 && $1 == --embed ]]; then
  destination="$2"
  identity="$3"
  if [[ -z "$identity" || "$identity" == - ]]; then
    echo 'Embedding Emoji Input requires the application signing identity.' >&2
    exit 2
  fi
  for arch in $4; do
    arch_flags+=(-arch "$arch")
  done
elif [[ $# != 0 ]]; then
  echo 'Usage: bash Scripts/build/build_input_method.sh [--embed DESTINATION IDENTITY "ARCHS"]' >&2
  exit 2
fi
src=EmojiInput
app="$destination/MaccyXT Emoji Input.app"
binary="$app/Contents/MacOS/MaccyXTEmojiInput"
mkdir -p "$app/Contents/MacOS"
/usr/bin/plutil -lint "$src/Info.plist"
cp "$src/Info.plist" "$app/Contents/Info.plist"
/usr/bin/xcrun clang -Wall -Wextra -Werror -fobjc-arc -framework AppKit \
  -framework InputMethodKit -framework Security ${arch_flags[@]+"${arch_flags[@]}"} "$src/main.m" -o "$binary"
sign_options=(--options runtime)
if [[ "${MACCY_DISTRIBUTION:-NO}" == YES ]]; then
  sign_options+=(--timestamp)
else
  sign_options+=(--timestamp=none)
fi
/usr/bin/codesign --force --sign "$identity" "${sign_options[@]}" "$app"
/usr/bin/codesign --verify --strict --test-requirement='=anchor apple generic and identifier "org.maccyxt.EmojiInput" and certificate leaf[subject.OU] = "JRKN97YM52"' "$app"
"$binary" --self-test
printf 'Emoji Input bundle: %s\n' "$app"
