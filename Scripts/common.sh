# Shared by the scripts that build, test and install Trice for Mac with SwiftPM and the Command Line
# Tools (MacPackage/). Sourced, not run.

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
package="$root/MacPackage"
bundle_id=com.jobloom.trice
# The toolchain swift and xcrun use: DEVELOPER_DIR when it is set, as in CI, else the selected one.
developer_dir="${DEVELOPER_DIR:-$(xcode-select -p)}"

fail() { echo "error: $*" >&2; exit 1; }

# The macOS SDK to build with. CI builds and tests the app with Xcode's macOS 26 SDK
# (.github/workflows/check.yml), so this takes the newest macOS 26 SDK installed: the app then
# behaves as CI checked it. Without one it takes the default SDK, which the sources build with too
# (see ViewState in App/LibraryParts.swift), and says so. TRICE_SDK=<path> picks another.
# `make check` keeps sdk_major the same as CI's Xcode.
sdk_major=26
trice_sdk() {
    if [[ -n "${TRICE_SDK:-}" ]]; then
        echo "$TRICE_SDK"
        return
    fi
    local candidates
    shopt -s nullglob
    candidates=("$developer_dir"/SDKs/MacOSX$sdk_major.*.sdk
                "$developer_dir"/Platforms/MacOSX.platform/Developer/SDKs/MacOSX$sdk_major.*.sdk)
    shopt -u nullglob
    if (( ${#candidates[@]} > 0 )); then
        printf '%s\n' "${candidates[@]}" | sort -V | tail -n 1
    else
        echo "warning: no macOS $sdk_major SDK, the one CI builds with; building with the default SDK." >&2
        xcrun --sdk macosx --show-sdk-path
    fi
}
SDKROOT="$(trice_sdk)"
export SDKROOT
[[ -f "$SDKROOT/SDKSettings.json" ]] || fail "$SDKROOT is not a macOS SDK."
sdk_version="$(plutil -extract Version raw -o - "$SDKROOT/SDKSettings.json")"

# SwiftPM compiles with SDKROOT, but its default build system links without telling clang the SDK,
# and the app would then say it was built with the macOS 14 SDK, its deployment target. macOS keeps
# the old behaviour of its frameworks for such an app. The flags give clang the SDK at link time;
# package-app.sh checks the version the app records.
swift_flags=(-Xswiftc -Xclang-linker -Xswiftc -isysroot -Xswiftc -Xclang-linker -Xswiftc "$SDKROOT")

# With only the Command Line Tools, SwiftPM can lose track of the Swift Testing macro plugin between
# builds (as in raker); its location is passed explicitly.
testing_flags=()
if [[ "$developer_dir" == *CommandLineTools* ]]; then
    testing_flags=(-Xswiftc -plugin-path -Xswiftc "$developer_dir/usr/lib/swift/host/plugins/testing")
fi

# Checks an app bundle built by package-app.sh: it has Trice's bundle ID and is signed ad hoc as
# that identifier, with the hardened runtime and the App Sandbox entitlements, and declares the Trice
# transfer type. macOS gives Trice's container, where the library is, to builds signed that way.
check_app() {
    local app="$1" details entitlements key
    codesign --verify --strict "$app" || fail "$app: its signature does not verify."
    details="$(codesign --display --verbose=2 "$app" 2>&1)"
    grep -qx "Identifier=$bundle_id" <<<"$details" || fail "$app is not signed as $bundle_id."
    grep -qx "Signature=adhoc" <<<"$details" || fail "$app is not signed ad hoc."
    grep -q "^CodeDirectory .*flags=.*runtime" <<<"$details" || fail "$app has no hardened runtime."
    entitlements="$(codesign --display --entitlements - --xml "$app" 2>/dev/null)"
    for key in com.apple.security.app-sandbox com.apple.security.files.user-selected.read-write \
               com.apple.security.network.client; do
        # plutil reads a dot as a key path separator, so the dots in the key are escaped.
        [[ "$(plutil -extract "${key//./\\.}" raw -o - - <<<"$entitlements" 2>/dev/null)" == true ]] \
            || fail "$app lacks the $key entitlement."
    done
    plutil -lint -s "$app/Contents/Info.plist" || fail "$app has an invalid Info.plist."
    [[ "$(plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist")" == "$bundle_id" ]] \
        || fail "$app's Info.plist is not $bundle_id's."
    # The type of the transfers Send to iPhone or iPad… makes, which Trice opens (Mac/Info.plist).
    [[ "$(plutil -extract UTExportedTypeDeclarations.0.UTTypeIdentifier raw -o - "$app/Contents/Info.plist")" \
        == com.jobloom.trice.transfer ]] || fail "$app doesn't declare the Trice transfer type."
}
