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

# The tests link Swift Testing, and what it needs, with @rpath. swift test finds them through the
# environment; the test host finds them in its Frameworks folder, where they are copied from where the
# Command Line Tools or Xcode keep them, through its own run path (MacPackage/Package.swift): the
# tests' run paths differ between SwiftPM's build systems.
search=("$developer_dir/Library/Developer/Frameworks" "$developer_dir/Library/Developer/usr/lib"
        "$developer_dir/Platforms/MacOSX.platform/Developer/Library/Frameworks"
        "$developer_dir/Platforms/MacOSX.platform/Developer/Library/PrivateFrameworks"
        "$developer_dir/Platforms/MacOSX.platform/Developer/usr/lib"
        "$developer_dir/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/macosx" "$developer_dir/usr/lib")
# Copies each @rpath library the Mach-O file $1 links into $frameworks, then the ones they link.
embed() {
    local name dir source
    for name in $(otool -L "$1" | awk 'NR > 1 && $1 ~ /^@rpath\// { sub(/^@rpath\//, "", $1); print $1 }'); do
        name="${name%%/*}"
        [[ -e "$frameworks/$name" ]] && continue
        source=""
        for dir in "${search[@]}"; do
            if [[ -e "$dir/$name" ]]; then source="$dir/$name"; break; fi
        done
        [[ -n "$source" ]] || fail "the tests link $name, which is not in $developer_dir."
        ditto "$source" "$frameworks/$name"
        if [[ -d "$source" ]]; then embed "$frameworks/$name/${name%.framework}"; else embed "$frameworks/$name"; fi
    done
}

mkdir -p "$root/build"
work="$(mktemp -d "$root/build/tests.XXXXXX")"
host="$work/TriceTestHost.app"
# macOS registers the host with Launch Services when it starts; it is forgotten with its folder.
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
trap '"$lsregister" -u "$host" >/dev/null 2>&1 || true; rm -rf "$work"' EXIT
mkdir -p "$host/Contents/MacOS" "$host/Contents/PlugIns"
cp "$bin_dir/TriceTestHost" "$host/Contents/MacOS/TriceTestHost"
plugin="$host/Contents/PlugIns/$(basename "$tests")"
ditto "$tests" "$plugin"
frameworks="$host/Contents/Frameworks"
mkdir -p "$frameworks"
embed "$plugin/Contents/MacOS/$(basename "$tests" .xctest)"
[[ -d "$frameworks/Testing.framework" ]] || fail "$(basename "$tests") does not link Swift Testing."
cat > "$host/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>TriceTestHost</string>
    <key>CFBundleIdentifier</key><string>$bundle_id.tests</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Trice Tests</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
# In the App Sandbox, as Trice is. Without the hardened runtime, as Xcode's test hosts are, so that it
# can load the tests and the Swift Testing framework of the Command Line Tools.
codesign --force --sign - --timestamp=none "$plugin"
codesign --force --sign - --timestamp=none --entitlements "$root/Mac/Trice.entitlements" "$host"

# XCTestConfigurationFilePath tells Trice it only hosts tests, as under Xcode, so it opens no library.
# ApplePersistenceIgnoreState: no windows from an earlier run come back, and macOS never asks whether
# to reopen them, as Xcode launches apps. Five minutes at most, in case the app never finishes
# launching; the tests take about one.
XCTestConfigurationFilePath="$plugin" \
    perl -e 'alarm shift; exec @ARGV' 300 env -u TRICE_UI_TEST_LIBRARY \
    "$host/Contents/MacOS/TriceTestHost" -ApplePersistenceIgnoreState YES
