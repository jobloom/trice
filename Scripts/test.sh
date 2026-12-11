#!/usr/bin/env bash
# Runs the tests this Mac can run without Xcode:
#   1. TriceCore's, with `swift test` in the root package;
#   2. the Mac app's unit tests, the TriceMac scheme's in Xcode (MacPackage's TriceMacTests), inside
#      a sandboxed test host built from the same sources, as Xcode runs them inside Trice. The host is
#      com.jobloom.trice.tests, so the tests stay out of the container that holds your library.
# The UI tests and the iPhone and iPad tests need Xcode; CI runs them.
#
#   TRICE_TEST_FILTER=<regex>   run only the Mac tests it matches, e.g. "MenuBarTests|SandboxTests"
#
# The Mac tests open windows, so they need a logged-in session (a locked screen is fine).
set -euo pipefail
. "$(dirname "$0")/common.sh"

if [[ -z "${TRICE_TEST_FILTER:-}" ]]; then
    echo "== TriceCore"
    (cd "$root" && swift test "${swift_flags[@]}" ${testing_flags[@]+"${testing_flags[@]}"})
fi

echo "== The Mac app, in a sandboxed test host"
swift build --package-path "$package" --build-tests "${swift_flags[@]}" ${testing_flags[@]+"${testing_flags[@]}"}
bin_dir="$(swift build --package-path "$package" --show-bin-path)"
shopt -s nullglob
found=("$bin_dir"/*.xctest)
shopt -u nullglob
(( ${#found[@]} == 1 )) || fail "expected one test bundle in $bin_dir."
tests="${found[0]}"

# Swift Testing, which the tests link with @rpath: where the Command Line Tools keep it, or Xcode.
if [[ -d "$developer_dir/Library/Developer/Frameworks/Testing.framework" ]]; then
    testing_framework="$developer_dir/Library/Developer/Frameworks/Testing.framework"
    testing_interop="$developer_dir/Library/Developer/usr/lib/lib_TestingInterop.dylib"
else
    testing_framework="$developer_dir/Platforms/MacOSX.platform/Developer/Library/Frameworks/Testing.framework"
    testing_interop="$developer_dir/Platforms/MacOSX.platform/Developer/usr/lib/lib_TestingInterop.dylib"
fi
[[ -d "$testing_framework" && -f "$testing_interop" ]] || fail "Swift Testing is not in $developer_dir."

mkdir -p "$root/build"
work="$(mktemp -d "$root/build/tests.XXXXXX")"
trap 'rm -rf "$work"' EXIT
host="$work/TriceTestHost.app"
mkdir -p "$host/Contents/MacOS" "$host/Contents/PlugIns"
cp "$bin_dir/TriceTestHost" "$host/Contents/MacOS/TriceTestHost"
plugin="$host/Contents/PlugIns/$(basename "$tests")"
ditto "$tests" "$plugin"
# swift test finds Swift Testing through the environment; a sandboxed app finds it in its bundle.
mkdir -p "$plugin/Contents/Frameworks"
ditto "$testing_framework" "$plugin/Contents/Frameworks/Testing.framework"
cp "$testing_interop" "$plugin/Contents/Frameworks/"
cat > "$host/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>TriceTestHost</string>
    <key>CFBundleIdentifier</key><string>$bundle_id.tests</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Trice</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
# In the App Sandbox, as Trice is. Without the hardened runtime, as Xcode's test hosts are, so that it
# can load the tests and the Swift Testing framework of the Command Line Tools.
codesign --force --sign - --timestamp=none "$plugin"
codesign --force --sign - --timestamp=none --entitlements "$root/Mac/Trice.entitlements" "$host"

# XCTestConfigurationFilePath tells Trice it only hosts tests, as under Xcode, so it opens no library.
# Ten minutes at most, in case the app never finishes launching.
XCTestConfigurationFilePath="$plugin" \
    perl -e 'alarm shift; exec @ARGV' 600 env -u TRICE_UI_TEST_LIBRARY "$host/Contents/MacOS/TriceTestHost"
