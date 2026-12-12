#!/usr/bin/env bash
# Checks that need no build:
#   - the scripts parse;
#   - MacPackage builds the files Xcode builds for the Mac app and its tests, and the Mac app's files
#     use no SwiftUI macro the Command Line Tools can't expand (check_sources.py);
#   - the local build uses the macOS SDK of CI's Xcode (sdk_major in common.sh);
#   - the entitlements, both apps' document types and the privacy manifest are valid, and both apps
#     declare the Trice transfer type.
set -euo pipefail
. "$(dirname "$0")/common.sh"

for script in "$root"/Scripts/*.sh; do bash -n "$script" || fail "$script does not parse."; done
python3 -I -c 'import ast, sys; ast.parse(open(sys.argv[1]).read(), sys.argv[1])' "$root/Scripts/check_sources.py"
python3 -I "$root/Scripts/check_sources.py" "$root"

ci_xcode="$(sed -n 's|.*DEVELOPER_DIR: /Applications/Xcode_\([0-9]*\)[.0-9]*\.app/.*|\1|p' \
    "$root/.github/workflows/check.yml" | head -n 1)"
[[ "$ci_xcode" == "$sdk_major" ]] \
    || fail "CI builds with Xcode $ci_xcode, but Scripts/common.sh builds with the macOS $sdk_major SDK."

plutil -lint -s "$root/Mac/Trice.entitlements" "$root/Mac/Info.plist" "$root/App/Info.plist" "$root/App/PrivacyInfo.xcprivacy"
# Both apps declare the transfer type that Send to iPhone or iPad… and Export… make, and open it.
for plist in "$root/Mac/Info.plist" "$root/App/Info.plist"; do
    [[ "$(plutil -extract UTExportedTypeDeclarations.0.UTTypeIdentifier raw -o - "$plist")" == com.jobloom.trice.transfer ]] \
        || fail "$plist doesn't declare the Trice transfer type."
done
echo "All checks passed."
