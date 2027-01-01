#!/bin/bash
# Pulls, builds gitty, and installs it on the devices listed in devices.local (yours alone, not in Git):
# one name on each line, as `xcrun devicectl list devices` has it, and `mac` for this Mac.
# ./build.sh [-c] [branch]: switches to the branch first (none: stays on this one). With -c, it builds only
# if there's something new.
set -euo pipefail
cd "$(dirname "$0")"

app=build/Build/Products/Release-iphoneos/gitty.app
log=build/xcodebuild.log

# Compiler errors and warnings with their code, each once.
diagnostics() {
    awk '
        /^ *[0-9]* *\|/ { if (show) print; next }
        /appintentsmetadataprocessor/ { show = 0; next }
        /(error|warning): / { show = !seen[$0]++; if (show) print; next }
        { show = 0 }
    '
}

green() { printf '\033[32m%s\033[0m\n' "$1"; }
red() { printf '\033[31m%s\033[0m\n' "$1"; }

# Installing kills a running gitty before it can save. With Settings opened over it, it goes to the
# background, where it saves. On a locked device that fails, but there it has saved already.
send_to_background() {
    if xcrun devicectl device info processes --timeout 20 --device "$1" 2>/dev/null | grep 'gitty\.app/gitty *$' >/dev/null; then
        xcrun devicectl device process launch --timeout 20 --device "$1" com.apple.Preferences >/dev/null 2>&1 && sleep 2
    fi
    return 0
}

install() {
    local list id
    list=$(xcrun devicectl list devices 2>&1)
    # Its hostname, without the UDID in parentheses after it. Several spaces set the columns apart: a name may have one.
    id=$(awk -F '   *' -v name="$1" 'index($0, name) { sub(/ .*/, "", $2); print $2; exit }' <<<"$list")
    if [ -z "$id" ]; then red "$1: not found. These are:"; echo "$list"; return 1; fi
    send_to_background "$id"
    if xcrun devicectl device install app --timeout 180 --device "$id" "$app" >"build/install-$1.log" 2>&1; then
        green "installed $1"
    else
        red "$1: install failed"; tail -n 5 "build/install-$1.log"; return 1
    fi
}

# By the end of its path: macOS runs an iPad app from a place of its own, not from /Applications.
mac_is_running() {
    ps -axo command= | awk '/gitty\.app\/gitty( |$)/ && !/CoreSimulator/ { found = 1 } END { exit !found }'
}

# The iPad app on this Mac, wrapped the way macOS wants it.
install_mac() {
    local target=/Applications/gitty.app new=build/mac/gitty.app udid
    udid=$(system_profiler SPHardwareDataType | awk '/Provisioning UDID/ { print $NF }')
    if [ -z "$udid" ] || ! security cms -D -i "$app/embedded.mobileprovision" 2>/dev/null | grep -i "$udid" >/dev/null; then
        red "mac: not in the provisioning profile. Run gitty once from Xcode on My Mac (Designed for iPad)."
        return 1
    fi
    if [ -e "$target" ] && [ ! -d "$target/Wrapper" ]; then
        red "mac: $target is another kind of app, left alone"; return 1
    fi
    # Closed as with Cmd-Q, waiting up to 10 seconds. Left open, it'd crash once it needs a file that's gone.
    if mac_is_running; then
        osascript -e 'quit app id "com.rpopic.gitty"' >/dev/null 2>&1 || true
        for _ in 1 2 3 4 5 6 7 8 9 10; do mac_is_running || break; sleep 1; done
        if mac_is_running; then red "mac: gitty is still open. Quit it, then run this again."; return 1; fi
    fi
    if rm -rf "$new" && mkdir -p "$new/Wrapper" && ditto "$app" "$new/Wrapper/gitty.app" \
        && ln -s Wrapper/gitty.app "$new/WrappedBundle" \
        && rm -rf "$target" && mv "$new" "$target"
    then
        green "installed mac"
    else
        red "mac: install failed"; return 1
    fi
}

only_new= branch=
for arg in "$@"; do
    case $arg in
        -c) only_new=1 ;;
        -*) echo "usage: ./build.sh [-c] [branch]"; exit 1 ;;
        *) branch=$arg ;;
    esac
done

old=$(git rev-parse HEAD)
if [ -n "$branch" ]; then
    git fetch --quiet  # it may be new
    git switch --quiet "$branch"
fi
git status --short --branch
git pull --quiet --ff-only
# What's new, the oldest first, and how much it changed.
git --no-pager log --reverse --format='- %s' "$old..HEAD"
git --no-pager diff --shortstat "$old" HEAD
if [ -n "$only_new" ] && [ "$old" = "$(git rev-parse HEAD)" ]; then echo "nothing new, not built"; exit; fi

mkdir -p build
echo "building…"
if ! xcodebuild -project gitty.xcodeproj -scheme gitty -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath build \
    -allowProvisioningUpdates build 2>&1 | tee "$log" | diagnostics
then
    red "BUILD FAILED, full log: $log"
    exit 1
fi
echo "build succeeded"

if [ ! -f devices.local ]; then echo "not installed: list your devices in devices.local"; exit; fi

# All at once, so one that fails or hangs doesn't hold up the others.
trap 'kill 0' INT
pids=()
while read -r name || [ -n "$name" ]; do
    case $name in
        "") continue ;;
        mac) (install_mac || exit 1) & ;;
        *) (install "$name" || exit 1) </dev/null & ;;
    esac
    pids+=($!)
done <devices.local
failed=0
for pid in ${pids[@]+"${pids[@]}"}; do wait "$pid" || failed=1; done
exit $failed
