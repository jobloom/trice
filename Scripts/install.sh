#!/usr/bin/env bash
# Builds an optimized Trice.app (package-app.sh), installs it in ~/Applications in place of the copy
# there, and opens it. Run it again after `git pull` to update.
#
#   INSTALL_DIR=...  install somewhere else (default: ~/Applications)
#   NO_LAUNCH=1      install without opening the app
#
# A running Trice is quit first, as ⌘Q quits it, so it saves the position of what is playing. The
# library stays where it is, in Trice's container: the new build has the same bundle ID, sandbox and
# kind of signature as the one it replaces, so it opens the same library.
set -euo pipefail
. "$(dirname "$0")/common.sh"

install_dir="${INSTALL_DIR:-$HOME/Applications}"
"$root/Scripts/package-app.sh"

# How many copies of Trice are running; with "quit", each is asked to quit first. This is AppKit's
# NSRunningApplication, through JavaScript for Automation: the normal quit, as ⌘Q, which needs no
# permission to control another app. It is only called as `running="$(trice ...)"`, so that without
# an answer the install stops (set -e): the app must not be replaced while it runs.
trice() {
    local count
    count="$(osascript -l JavaScript -e "ObjC.import('AppKit');
        const apps = \$.NSRunningApplication.runningApplicationsWithBundleIdentifier('$bundle_id');
        if ('$1' === 'quit') { for (let i = 0; i < apps.count; i++) apps.objectAtIndex(i).terminate; }
        apps.count")" || fail "could not ask macOS whether Trice is running."
    [[ "$count" =~ ^[0-9]+$ ]] || fail "could not tell whether Trice is running: \"$count\"."
    echo "$count"
}
running="$(trice count)"
if (( running > 0 )); then
    echo "Quitting Trice"
    running="$(trice quit)"
    for _ in $(seq 150); do
        running="$(trice count)"
        (( running == 0 )) && break
        sleep 0.2
    done
    (( running == 0 )) || fail "Trice is still open after 30 s; quit it, then run the install again."
fi

# The new copy is checked next to the old one, then takes its place. The old one moves aside until
# then, and comes back if the new one can't go in.
mkdir -p "$install_dir"
incoming="$install_dir/.Trice.app.incoming"
previous="$install_dir/.Trice.app.previous"
rm -rf "$incoming" "$previous"
trap 'rm -rf "$incoming"' EXIT
ditto "$root/build/Trice.app" "$incoming"
check_app "$incoming"
if [[ -e "$install_dir/Trice.app" ]]; then
    mv "$install_dir/Trice.app" "$previous"
fi
if ! mv "$incoming" "$install_dir/Trice.app"; then
    if [[ -e "$previous" ]]; then mv "$previous" "$install_dir/Trice.app"; fi
    fail "could not put the new Trice in $install_dir; the previous one is back."
fi
rm -rf "$previous"
echo "Installed $install_dir/Trice.app"
echo "Its library: ~/Library/Containers/$bundle_id/Data/Library/Application Support/Trice"

if [[ "${NO_LAUNCH:-0}" != 1 ]]; then
    open "$install_dir/Trice.app"
fi
