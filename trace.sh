#!/bin/bash
# ./trace.sh <file.trace>: a Time Profiler recording's first run as text, in build/trace.zip, without opening
# Instruments. It has device and folder names: not for Git.
set -euo pipefail

out=$(dirname "$0")/build
mkdir -p "$out"
rm -f "$out/trace.zip"  # zip would add to it
xcrun xctrace export --input "$1" --toc --output "$out/toc.xml"
xcrun xctrace export --input "$1" --output "$out/profile.xml" \
    --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]'
zip -j "$out/trace.zip" "$out/toc.xml" "$out/profile.xml"
rm "$out/toc.xml" "$out/profile.xml"
