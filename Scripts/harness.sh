#!/bin/zsh
set -euo pipefail
root="${0:A:h:h}"
work="${TRIO_WORK_DIR:-$root/.build-work}"
mkdir -p "$work/harness"
work="${work:A}"
source "$root/Scripts/signing.sh"

mode="${1:?usage: harness.sh monitor|settings|bench|gallery|redaction|focus|scroll|live|windows|record|looks|switcher|clipboard|capture|pin}"
app="$work/harness/TrioHarness.app"
report="$work/harness/report-$mode-$(date +%s).txt"
flags=(-c release -Xswiftc -DDEBUG --scratch-path "$work/harness/build")

cd "$root"
swift build $flags
mkdir -p "$app/Contents/MacOS"
ditto "$(swift build $flags --show-bin-path)/Trio" "$app/Contents/MacOS/Trio"
ditto Resources/Info.plist "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string local.trio.harness "$app/Contents/Info.plist"
plutil -replace CFBundleName -string TrioHarness "$app/Contents/Info.plist"
sign_app "$app"

case $mode in
    # focus and scroll run as a child of the terminal, so they use the terminal's permissions.
    focus)
        export TRIO_STATE="$work/harness/fixture-state"
        clean() { pkill -f "$app/Contents/MacOS/Trio" || true; rm -r "$TRIO_STATE".* 2>/dev/null || true }
        clean
        sleep 0.5
        open -n --env TRIO_HARNESS=fixture --env TRIO_STATE="$TRIO_STATE" "$app"
        sleep 2
        TRIO_HARNESS="$mode" TRIO_REPORT="$report" "$app/Contents/MacOS/Trio"
        clean
        cat "$report" ;;
    scroll|live|windows|record|looks)
        TRIO_HARNESS="$mode" TRIO_REPORT="$report" "$app/Contents/MacOS/Trio"
        cat "$report" ;;
    monitor|settings|bench|gallery|redaction)
        open -n -W --env TRIO_HARNESS="$mode" --env TRIO_REPORT="$report" "$app"
        cat "$report" ;;
    *) open -n --env TRIO_HARNESS="$mode" "$app" ;;
esac
