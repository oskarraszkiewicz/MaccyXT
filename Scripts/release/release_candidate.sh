#!/usr/bin/env bash
# Build the current source inventory (including new files) without staging it
# in Git, reading the checkout's .env, or touching the installed application.
set -euo pipefail
cd "$(dirname "$0")/../.."
packages=build/UnicodeValidation/SourcePackages
if [[ $# -gt 0 && $1 != --* ]]; then
  packages=$1
  shift
fi
if [[ $# -gt 1 || ( $# == 1 && $1 != --timestamp ) ]]; then
  echo 'Usage: bash Scripts/release/release_candidate.sh [EXISTING_SOURCE_PACKAGES] [--timestamp]' >&2
  exit 2
fi
SOURCE_PACKAGES_DIR="$(cd "$packages" && pwd -P)"
export SOURCE_PACKAGES_DIR
python3 -B Scripts/build/check_cached_xcode_packages.py "$SOURCE_PACKAGES_DIR"
export MACCY_DISTRIBUTION=NO
mode=package-local
if [[ ${1:-} == --timestamp ]]; then
  export MACCY_DISTRIBUTION=YES
  mode=package
fi
mkdir -p build/ReleaseCandidate
work="$(mktemp -d "$PWD/build/ReleaseCandidate/run.XXXXXX")"
echo "Candidate: $work"

# Include non-ignored project inputs, not DerivedData, ignored local state,
# deleted files still in the index, or files outside the source tree.
python3 -B - "$work" <<'PY'
import os
from pathlib import Path
import shutil
import subprocess
import sys

root = Path.cwd()
source = Path(sys.argv[1]) / "source"
paths = subprocess.check_output(["git", "ls-files", "-co", "--exclude-standard", "-z"])
for entry in sorted(set(paths.split(b"\0")) - {b""}):
    path = Path(os.fsdecode(entry))
    if ".decox" in path.parts:
        continue
    if path.parts[0] in {".git", "build", "target"} or (path.name.startswith(".env") and path.name != ".env.example"):
        sys.exit(f"Unexpected private or generated file: {path}")
    if path.is_symlink() or path.resolve() != root / path:
        sys.exit(f"Unexpected source symlink: {path}")
    if not path.exists():
        continue
    destination = source / path
    destination.parent.mkdir(exist_ok=True, parents=True)
    shutil.copy2(path, destination)
PY

cd "$work/source"
python3 -B Scripts/build/check_cached_xcode_packages.py "$SOURCE_PACKAGES_DIR"
/usr/bin/ditto -c -k --norsrc --keepParent "$work/source" "$work/MaccyXT-sources.zip"
export DERIVED_DATA_DIR="$work/DerivedData" MACCY_BUILD_STAGE_DIR="$work/staged"
export CONFIGURATION=Release SCHEME=Maccy
if ! /bin/bash build.sh --build > "$work/build.log" 2>&1; then
  tail -n 40 "$work/build.log" >&2
  exit 1
fi
app="$MACCY_BUILD_STAGE_DIR/MaccyXT.app"
version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
build=$(/usr/bin/plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")
archive="$work/MaccyXT-$version-$build.zip"
/bin/bash Scripts/release/release.sh "$mode" "$app" "$archive"
"$app/Contents/Helpers/MaccyXT Emoji Input.app/Contents/MacOS/MaccyXTEmojiInput" --self-test
cd "$work"
artifacts=(MaccyXT-sources.zip "$(basename "$archive")")
if [[ "$mode" == package ]]; then artifacts+=("$(basename "$archive").sig"); fi
/usr/bin/shasum -a 256 "${artifacts[@]}" > SHA256SUMS
/usr/bin/shasum -a 256 -c SHA256SUMS
