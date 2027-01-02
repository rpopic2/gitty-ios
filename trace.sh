#!/bin/bash
# ./trace.sh [-a] [-d <device>]: opens gitty on that device (none: the first one in devices.local, see build.sh)
# and records it with Time Profiler until Ctrl-C. With -a, it records the gitty that's open already. ./trace.sh -f <file.trace>: takes a recording from Instruments
# instead (its first run). Either way it ends up as text in build/trace.zip. It has device and folder names: not
# for Git.
set -euo pipefail

root=$(dirname "$0")
out=$root/build
mkdir -p "$out"
usage() { echo "usage: ./trace.sh [-a] [-d <device>] or ./trace.sh -f <file.trace>"; exit 1; }
new=$out/new.trace  # the last one stays until this one is ready
device= trace= target=(--launch -- com.rpopic.gitty)
while getopts ad:f: flag; do
    case $flag in
        a) target=(--attach gitty) ;;
        d) device=$OPTARG ;;
        f) trace=$OPTARG ;;
        *) usage ;;
    esac
done
if [ $# -ge $OPTIND ]; then usage; fi

if [ -z "$trace" ]; then
    trace=$new
    if [ -z "$device" ]; then device=$(grep -vx -m 1 -e mac -e '' "$root/devices.local"); fi
    read -rp "Return to record gitty on $device, Ctrl-C to cancel "
    rm -rf "$trace"  # it doesn't replace one
    trap : INT  # Ctrl-C stops only the recording
    xcrun xctrace record --template 'Time Profiler' --device "$device" --output "$trace" \
        "${target[@]}" || true  # stopped, it may count as failed
    trap - INT
    if [ ! -e "$trace" ]; then echo "nothing recorded"; exit 1; fi
fi

echo "exporting, this can take a few minutes…"
xcrun xctrace export --input "$trace" --toc --output "$out/toc.xml"
xcrun xctrace export --input "$trace" --output "$out/profile.xml" \
    --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]'
if [ "$trace" = "$new" ]; then
    trace=$out/gitty.trace
    rm -rf "$trace"
    mv "$new" "$trace"
fi
rm -f "$out/trace.zip"  # zip would add to it
zip -qj "$out/trace.zip" "$out/toc.xml" "$out/profile.xml"
rm "$out/toc.xml" "$out/profile.xml"
echo "recording: $trace"
echo "as text:   $out/trace.zip"
printf '\033]9;gitty: trace.zip is ready\007'  # the terminal's notification, if it has them
