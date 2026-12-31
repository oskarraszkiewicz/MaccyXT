# Project-specific inputs for the shared build.sh driver.
if [[ -f "$ROOT_DIR/.env" ]]; then
    source "$ROOT_DIR/.env"
fi
if [[ -n "${MACCY_BUILD_STAGE_DIR:-}" ]]; then
    TARGET_DIR="$MACCY_BUILD_STAGE_DIR"
fi

APP_NAME=MaccyXT
APP_BUNDLE_ID=xyz.raszkiewicz.MaccyExtended
APP_EXECUTABLE=MaccyXT

find_developer_dir() {
    local candidate
    if [[ -n "${DEVELOPER_DIR:-}" ]]; then
        printf '%s\n' "$DEVELOPER_DIR"
        return
    fi
    candidate="/Applications/Xcode.app/Contents/Developer"
    if [[ -x "$candidate/usr/bin/xcodebuild" ]]; then
        printf '%s\n' "$candidate"
        return
    fi
    candidate="$(/usr/bin/xcode-select -p 2>/dev/null || true)"
    [[ -x "$candidate/usr/bin/xcodebuild" ]] || return 1
    printf '%s\n' "$candidate"
}

build_product() {
    local project="$ROOT_DIR/Maccy.xcodeproj" scheme="${SCHEME:-Maccy}"
    local configuration="${CONFIGURATION:-Release}" jobs="${JOBS:-4}"
    local build_dir="${BUILD_DIR:-$ROOT_DIR/build}" derived_data_dir xcodebuild
    derived_data_dir="${DERIVED_DATA_DIR:-$build_dir/DerivedData}"

    if [[ ! -d "$project" ]]; then
        printf 'Error: project not found: %s\n' "$project" >&2
        return 1
    fi
    if ! DEVELOPER_DIR="$(find_developer_dir)"; then
        printf '%s\n' 'Error: set DEVELOPER_DIR to a complete Xcode installation.' >&2
        return 1
    fi
    export DEVELOPER_DIR
    xcodebuild="$DEVELOPER_DIR/usr/bin/xcodebuild"
    if ! "$xcodebuild" -version >/dev/null 2>&1; then
        printf 'Error: xcodebuild could not start in %s.\n' "$DEVELOPER_DIR" >&2
        return 1
    fi

    local args=(-project "$project" -scheme "$scheme" -configuration "$configuration"
                -destination 'platform=macOS' -derivedDataPath "$derived_data_dir"
                -jobs "$jobs" ENABLE_CODE_COVERAGE=NO)
    # Distribution requires Apple's timestamp service; ordinary builds remain offline-capable.
    if [[ "${MACCY_DISTRIBUTION:-NO}" == YES ]]; then
        if [[ "$configuration" != Release ]]; then
            printf '%s\n' 'Error: distribution requires the Release configuration.' >&2
            return 1
        fi
        # This build is distributed directly, without Xcode's archive export
        # step that normally strips the debugger entitlement.
        args+=(MACCY_DISTRIBUTION=YES CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO
               OTHER_CODE_SIGN_FLAGS=--timestamp
               ONLY_ACTIVE_ARCH=NO "ARCHS=arm64 x86_64")
    elif [[ "${MACCY_DISTRIBUTION:-NO}" != NO ]]; then
        printf '%s\n' 'Error: MACCY_DISTRIBUTION must be YES or NO.' >&2
        return 1
    fi
    if [[ -n "${SOURCE_PACKAGES_DIR:-}" ]]; then
        python3 Scripts/build/check_cached_xcode_packages.py "$SOURCE_PACKAGES_DIR"
        args+=(-clonedSourcePackagesDirPath "$SOURCE_PACKAGES_DIR"
               -disableAutomaticPackageResolution -skipPackageUpdates)
    fi

    printf 'Building %s (%s, %s parallel jobs)...\n' "$APP_NAME" "$configuration" "$jobs"
    "$xcodebuild" "${args[@]}" build
    BUILT_APP="$derived_data_dir/Build/Products/$configuration/$APP_NAME.app"
    if [[ ! -d "$BUILT_APP" ]]; then
        printf 'Error: build did not produce %s.\n' "$BUILT_APP" >&2
        return 1
    fi
}
