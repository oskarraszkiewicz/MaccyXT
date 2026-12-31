#!/usr/bin/env bash
# Keep this driver identical in MaccyXT and MenuBar Studio.
set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

usage() {
    cat <<EOF
Usage: $0 [--build|--run|--install|--replace]

  --build    Build and verify with Apple signing; stage in target/ without launching (default).
  --run      Build and launch the staged copy without stopping the running app.
  --install  Build, replace the app in /Applications, and launch it.
  --replace  Same as --install.
EOF
}

mode="${1:---build}"
if [[ $# -gt 1 ]]; then usage >&2; exit 2; fi
case "$mode" in
    --build|--run) installing=false ;;
    --install|--replace) installing=true ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'Error: unknown mode: %s\n' "$mode" >&2; usage >&2; exit 2 ;;
esac

cd -- "$ROOT_DIR"
source "$ROOT_DIR/Scripts/build/build-product.sh"

app_name="$APP_NAME.app"
destination="${TARGET_DIR:-$ROOT_DIR/target}"
needs_admin=false

if $installing; then
    destination=/Applications
    if [[ ! -w "$destination" ]]; then
        printf 'Administrator privileges are required to install %s in /Applications.\n' "$APP_NAME"
        /usr/bin/sudo -v
        needs_admin=true
    fi
fi

at_destination() {
    if $needs_admin; then /usr/bin/sudo "$@"; else "$@"; fi
}

verify() {
    /usr/bin/codesign --verify --deep --strict --test-requirement='=anchor apple generic' "$1"
}

stop_running_app() {
    # Give the app a chance to save its state and restore any system settings.
    /usr/bin/osascript -l JavaScript - "$APP_BUNDLE_ID" <<'JXA'
ObjC.import('AppKit')
function run(argv) {
    const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(argv[0])
    for (let index = 0; index < Number(apps.count); index++) {
        const app = apps.objectAtIndex(index)
        if (!app.terminated && !app.terminate) throw Error('The running application refused to quit.')
    }
}
JXA
    for ((attempt = 0; attempt < 20; attempt++)); do
        if ! /usr/bin/pgrep -U "$UID" -x "$APP_EXECUTABLE" >/dev/null; then return; fi
        /bin/sleep 0.25
    done
    printf 'Error: %s did not stop.\n' "$APP_NAME" >&2
    return 1
}

build_product
verify "$BUILT_APP"

if ! $installing; then /bin/mkdir -p -- "$destination"; fi
app="$destination/$app_name"
stage="$(at_destination /usr/bin/mktemp -d "$destination/.app-build.XXXXXX")"
staged_app="$stage/$app_name"
backup="$stage/previous"
cleanup() {
    if [[ -e "$backup" || -L "$backup" ]]; then
        printf 'Previous app retained at: %s\n' "$backup" >&2
    else
        at_destination /bin/rm -rf -- "$stage"
    fi
}
trap cleanup EXIT

# Check the copy before quitting the running app or touching the previous build.
if $needs_admin; then at_destination /bin/chmod 755 "$stage"; fi
at_destination /usr/bin/ditto "$BUILT_APP" "$staged_app"
verify "$staged_app"
if $installing; then stop_running_app; fi

if [[ -e "$app" || -L "$app" ]]; then at_destination /bin/mv -- "$app" "$backup"; fi
if ! at_destination /bin/mv -- "$staged_app" "$app" || ! verify "$app"; then
    if [[ ! -e "$staged_app" ]]; then at_destination /bin/mv -- "$app" "$staged_app"; fi
    if [[ -e "$backup" || -L "$backup" ]]; then at_destination /bin/mv -- "$backup" "$app"; fi
    exit 1
fi
if [[ -e "$backup" || -L "$backup" ]]; then at_destination /bin/rm -rf -- "$backup"; fi

if $installing; then
    # Force a fresh LaunchServices registration for the replaced bundle.
    # In-place replacement can leave a stale trusted-signature entry, which
    # makes location authorization resolution fail for this app (Wi-Fi SSIDs
    # stay redacted even after the user grants location permission).
    lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    at_destination "$lsregister" -u "$app" >/dev/null 2>&1 || true
    at_destination "$lsregister" -f "$app" >/dev/null 2>&1 || true
fi

if $installing; then printf 'Installed: %s\n' "$app"; else printf 'Ready: %s\n' "$app"; fi
if [[ "$mode" != --build ]]; then /usr/bin/open -n "$app"; fi
