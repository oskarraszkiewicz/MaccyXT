#!/usr/bin/env bash
# Requires Xcode and existing pinned checkouts. Pass [--packages PATH], a test plan, then optional
# --no-focus to skip tests presenting windows, then optional MaccyTests
# class names or ClassName/testMethod selectors.
set -euo pipefail
cd "$(dirname "$0")/../.."
packages=build/UnicodeValidation/SourcePackages
if [[ ${1:-} == --packages ]]; then
  packages="${2:?Expected a SourcePackages directory after --packages}"
  shift 2
fi
plan="${1:-Maccy}"
if (( $# )); then shift; fi
case "$plan" in
  Maccy|MaccyBenchmarks) ;;
  *) echo "Expected Maccy or MaccyBenchmarks" >&2; exit 2 ;;
esac
python3 Scripts/build/check_cached_xcode_packages.py "$packages"
mkdir -p build/UnicodeValidation
tests=()
if [[ "${1:-}" == --no-focus ]]; then
  shift
  for selector in \
    PreferencesWindowTests \
    ScriptConsoleTests/testOpeningConsoleCancelsPendingSnippetInsertion \
    ScriptConsoleTests/testNativeInputEditorAndReturnSubmitOneLiteralLine \
    ScriptConsoleTests/testQuickSearchScriptActionOpensAnInteractiveConsole \
    ScriptConsoleTests/testConsoleWindowHasVisibleInputAndLogAndClosingCancelsExecution \
    SnippetTests/testInsertionWindowDoesNotCollapseItsFormAndPreview \
    SnippetTests/testDynamicLinkUsesTheSameNonCollapsedInputForm \
    UnicodeCatalogTests/testPopupSearchFocusRoutesKeyboardEventsAfterOpeningAndReopeningAllModes \
    UnicodeCatalogTests/testRepeatedPopupPresentationAndKeyboardFocus \
    PerformanceTests/testConsoleMegabyteLogStreamingAndNativeRendering; do
    tests+=("-skip-testing:MaccyTests/$selector")
  done
fi
for selector in "$@"; do tests+=("-only-testing:MaccyTests/$selector"); done
if (( ! $# )); then tests+=("-only-testing:MaccyTests"); fi
log="${MACCY_TEST_LOG:-build/UnicodeValidation/$plan-unit.log}"
if /usr/bin/xcrun xcodebuild -project Maccy.xcodeproj -scheme Maccy -configuration Release \
  -testPlan "$plan" -destination "platform=macOS,arch=$(uname -m)" \
  -derivedDataPath build/UnicodeValidation/DerivedData -clonedSourcePackagesDirPath "$packages" \
  -disableAutomaticPackageResolution -skipPackageUpdates -parallel-testing-enabled NO -jobs 2 \
  ENABLE_TESTABILITY=YES ENABLE_CODE_COVERAGE=NO \
  "${tests[@]}" test > "$log" 2>&1; then
  echo "Tests passed: $log"
  tail -n 10 "$log"
else
  status=$?
  tail -n 30 "$log" >&2
  exit "$status"
fi
