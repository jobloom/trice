#!/usr/bin/env bash
# Builds Trice.app for this Mac from MacPackage/ with SwiftPM and the Command Line Tools, signs it
# to run locally and checks it before it replaces build/Trice.app. Nothing is fetched.
#
#   CONFIG=debug|release   (default: release)
#
# It is the app Xcode's TriceMac target builds: bundle ID com.jobloom.trice, the App Sandbox with
# Mac/Trice.entitlements, the hardened runtime and an ad-hoc signature, as CI's builds have. So it
# opens the same library, in Trice's container.
set -euo pipefail
. "$(dirname "$0")/common.sh"

config="${CONFIG:-release}"
[[ "$config" == debug || "$config" == release ]] || fail "CONFIG must be debug or release."

swift build --package-path "$package" -c "$config" --product Trice "${swift_flags[@]}"
bin_dir="$(swift build --package-path "$package" -c "$config" --show-bin-path "${swift_flags[@]}")"
recorded="$(vtool -show-build "$bin_dir/Trice" | awk '$1 == "sdk" { print $2; exit }')"
[[ "$recorded" == "$sdk_version" ]] \
    || fail "Trice says it was built with the macOS $recorded SDK, not $sdk_version ($SDKROOT)."

mkdir -p "$root/build"
staging="$(mktemp -d "$root/build/package.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
app="$staging/Trice.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin_dir/Trice" "$app/Contents/MacOS/Trice"

# The icon, from the Mac sizes in the asset catalog: only Xcode compiles the catalog itself.
icons="$root/App/Assets.xcassets/AppIcon.appiconset"
mkdir "$staging/AppIcon.iconset"
for size in 16 32 128 256 512; do
    cp "$icons/Mac-$size.png" "$staging/AppIcon.iconset/icon_${size}x${size}.png"
    cp "$icons/Mac-$size@2x.png" "$staging/AppIcon.iconset/icon_${size}x${size}@2x.png"
done
iconutil --convert icns --output "$app/Contents/Resources/AppIcon.icns" "$staging/AppIcon.iconset"
cp "$root/App/PrivacyInfo.xcprivacy" "$app/Contents/Resources/"

# The keys Xcode writes for TriceMac, and the version from Config/Version.xcconfig, as there.
version="$(sed -n 's/^MARKETING_VERSION = //p' "$root/Config/Version.xcconfig")"
build="$(sed -n 's/^CURRENT_PROJECT_VERSION = //p' "$root/Config/Version.xcconfig")"
[[ -n "$version" && -n "$build" ]] || fail "Config/Version.xcconfig has no version."
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleDisplayName</key><string>Trice</string>
    <key>CFBundleExecutable</key><string>Trice</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>$bundle_id</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Trice</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
    <key>CFBundleVersion</key><string>$build</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
PLIST
# The files Trice opens from Finder's Open With and its Dock icon, as Xcode adds them (Mac/Info.plist).
/usr/libexec/PlistBuddy -c "Merge $root/Mac/Info.plist" "$app/Contents/Info.plist" >/dev/null
printf 'APPL????' > "$app/Contents/PkgInfo"

# Signed ad hoc, to run on this Mac, with the hardened runtime and the sandbox entitlements. No
# secure timestamp: signing needs no network.
codesign --force --sign - --options runtime --entitlements "$root/Mac/Trice.entitlements" \
    --timestamp=none "$app"
check_app "$app"

# Replace the previous build only after the new one passes its checks.
rm -rf "$root/build/Trice.app"
mv "$app" "$root/build/Trice.app"
echo "Built $root/build/Trice.app ($config, macOS $sdk_version SDK)"
