#!/usr/bin/env bash
# Verify a distribution build or package it without publishing or notarizing it.
set -euo pipefail
usage() {
  echo 'Usage: bash Scripts/release/release.sh verify[-local] APP | package[-local] APP OUTPUT.zip' >&2
  exit 2
}
[[ $# -ge 2 ]] || usage
mode=$1
app=$2
case "$mode:$#" in verify:2|package:3|verify-local:2|package-local:3) ;; *) usage ;; esac
verify_bundle() {
  local bundle=$1 identifier=$2 details executable arch archs requirement
  requirement="anchor apple generic and identifier \"$identifier\" and certificate leaf[subject.OU] = \"JRKN97YM52\""
  if [[ "$mode" != *-local ]]; then
    requirement+=' and !(entitlement["com.apple.security.get-task-allow"] exists)'
  fi
  if ! /usr/bin/codesign --verify --all-architectures --deep --strict \
    --test-requirement="=$requirement" "$bundle"; then
    echo "Signature check failed for $bundle (expected $identifier, team JRKN97YM52)." >&2
    if [[ "$mode" != *-local ]]; then
      echo 'Distribution signatures must not include com.apple.security.get-task-allow.' >&2
    fi
    return 1
  fi
  executable="$bundle/Contents/MacOS/$(/usr/bin/plutil -extract CFBundleExecutable raw "$bundle/Contents/Info.plist")"
  archs=$(/usr/bin/lipo -archs "$executable")
  if [[ "$mode" != *-local && ( " $archs " != *" arm64 "* || " $archs " != *" x86_64 "* ) ]]; then
    echo "Universal app required: $bundle (found: $archs)" >&2; return 1
  fi
  for arch in $archs; do
    details=$(/usr/bin/codesign -dvvv --arch "$arch" "$bundle" 2>&1)
    [[ "$details" == *'Authority=Developer ID Application:'* ]] || { echo "Developer ID Application signature required: $bundle ($arch)" >&2; return 1; }
    if [[ "$mode" != *-local && "$details" != *'Timestamp='* ]]; then
      echo "Secure timestamp required: $bundle ($arch)" >&2
      return 1
    fi
    [[ "$details" =~ flags=.*\(.*runtime.*\) ]] || { echo "Hardened runtime required: $bundle ($arch)" >&2; return 1; }
  done
}
verify_app() {
  local helper="$1/Contents/Helpers/MaccyXT Emoji Input.app" resource
  [[ -d "$1" && -d "$helper" ]] || { echo 'Missing app or embedded Emoji Input helper.' >&2; return 1; }
  verify_bundle "$1" xyz.raszkiewicz.MaccyExtended
  verify_bundle "$helper" org.maccyxt.EmojiInput
  for resource in LICENSE THIRD_PARTY_NOTICES.txt Unicode/LICENSE.txt Unicode/UnicodeCatalog.sqlite; do
    [[ -s "$1/Contents/Resources/$resource" ]] || { echo "Missing resource: $resource" >&2; return 1; }
  done
}
sign_update() {
  local archive=$1 checked_app=$2 bin expected actual signature
  bin=${SPARKLE_BIN:-${SOURCE_PACKAGES_DIR:-build/UnicodeValidation/SourcePackages}/artifacts/sparkle/Sparkle/bin}
  if [[ ! -x "$bin/generate_keys" || ! -x "$bin/sign_update" ]]; then
    echo 'Set SPARKLE_BIN to the pinned Sparkle bin directory.' >&2
    return 1
  fi
  expected=$(/usr/bin/plutil -extract SUPublicEDKey raw "$checked_app/Contents/Info.plist")
  actual=$("$bin/generate_keys" --account MaccyXT -p)
  if [[ -z "$actual" || "$actual" != "$expected" ]]; then
    echo 'The MaccyXT Sparkle key does not match the packaged app.' >&2
    return 1
  fi
  signature=$("$bin/sign_update" --account MaccyXT -p "$archive")
  "$bin/sign_update" --account MaccyXT --verify "$archive" "$signature"
  printf '%s\n' "$signature" > "$archive.sig"
}
verify_app "$app"
echo 'Host and helper: strict Developer ID signatures, bundle IDs, team and hardened runtime verified.'
if [[ "$mode" == *-local ]]; then
  echo 'Local build only. Secure timestamps not required; do not distribute.'
else
  echo 'Universal arm64 and x86_64 binaries with secure timestamps and no debugger entitlement verified.'
fi
if [[ "$mode" == package* ]]; then
  output=$3
  [[ "$output" == *.zip && ! -e "$output" && ! -L "$output" ]] || { echo 'Output must be a new .zip file.' >&2; exit 1; }
  if [[ "$mode" == package && ( -e "$output.sig" || -L "$output.sig" ) ]]; then
    echo 'Refusing to overwrite an existing Sparkle signature.' >&2; exit 1
  fi
  [[ -d "$(dirname "$output")" ]] || { echo 'Output directory must already exist.' >&2; exit 1; }
  work=$(/usr/bin/mktemp -d "$(dirname "$output")/.package.XXXXXX")
  trap '/bin/rm -rf -- "$work"' EXIT
  /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$app" "$work/archive.zip"
  /usr/bin/ditto -x -k "$work/archive.zip" "$work/check"
  checked_app="$work/check/$(basename "$app")"
  verify_app "$checked_app"
  if [[ "$mode" == package ]]; then
    sign_update "$work/archive.zip" "$checked_app"
    /bin/ln "$work/archive.zip.sig" "$output.sig"
  fi
  /bin/ln "$work/archive.zip" "$output"
  echo "Created: $output (not notarized by this script)"
fi
