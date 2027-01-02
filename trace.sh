#!/bin/bash
# ./trace.sh: opens gitty on the first device in devices.local (see build.sh) and records it with Time Profiler
# until Ctrl-C. ./trace.sh -f <file.trace>: takes a recording from Instruments instead (its first run).
# Either way it ends up as text in build/trace.zip. It has device and folder names: not for Git.
set -euo pipefail

root=$(dirname "$0")
out=$root/build
mkdir -p "$out"
if [ "${1-}" = -f ] && [ $# = 2 ]; then
    trace=$2
elif [ $# = 0 ]; then
    trace=$out/gitty.trace
    device=$(grep -vx -m 1 -e mac -e '' "$root/devices.local")
    rm -rf "$trace"  # it doesn't replace one
    trap : INT  # Ctrl-C stops only the recording
    xcrun xctrace record --template 'Time Profiler' --device "$device" --output "$trace" \
        --launch -- com.rpopic.gitty || true  # stopped, it may count as failed
    trap - INT
    if [ ! -e "$trace" ]; then echo "nothing recorded"; exit 1; fi
else
    echo "usage: ./trace.sh [-f <file.trace>]"; exit 1
fi

echo "exporting, this can take a few minutes…"
rm -f "$out/trace.zip"  # zip would add to it
xcrun xctrace export --input "$trace" --toc --output "$out/toc.xml"
xcrun xctrace export --input "$trace" --output "$out/profile.xml" \
    --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]'
zip -j "$out/trace.zip" "$out/toc.xml" "$out/profile.xml"
rm "$out/toc.xml" "$out/profile.xml"
