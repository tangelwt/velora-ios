#!/bin/bash
# Run on a Mac with the iOS Simulator. No user accounts or push tokens.
set -euo pipefail
root=$(git rev-parse --show-toplevel)
cd "$root"
out=$1
mkdir -p "$out"
out=$(cd "$out" && pwd)
temp=$(mktemp -d)
device=""
cleanup() {
  if [[ -n "$device" ]]; then
    xcrun simctl shutdown "$device" || true
    xcrun simctl delete "$device" || true
  fi
  rm -rf "$temp"
}
trap cleanup EXIT
git archive HEAD | tar -xf - -C "$temp"
cd "$temp"
# Use the actual views in an isolated build. No fixture is compiled into Velora.
: > ChatXApp/iOSApp/ChatXApp.swift
cat ci/MemoryScreenFixture.swift >> ChatXApp/iOSApp/Features/GlobalCompanion/GlobalCompanionPrototypeView.swift
xcodebuild build -project Velora.xcodeproj -scheme Velora -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$temp/derived" \
  CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES ARCHS="$(uname -m)" -quiet
xcrun simctl list devices available -j > devices.json
read -r kind runtime < <(python3 - <<'PY'
import json
devices = json.load(open("devices.json"))["devices"]
choices = [(rt, d) for rt, group in devices.items() for d in group
           if ".iOS-" in rt and d["name"].startswith("iPhone")]
rt, device = max(choices, key=lambda pair: (pair[0], "Pro" in pair[1]["name"], pair[1]["name"]))
print(device["deviceTypeIdentifier"], rt)
PY
)
device=$(xcrun simctl create VeloraMemoryCheck "$kind" "$runtime")
xcrun simctl bootstatus "$device" -b
app="$temp/derived/Build/Products/Debug-iphonesimulator/Velora.app"
xcrun simctl install "$device" "$app"
for screen in list editor; do
  xcrun simctl launch --terminate-running-process "$device" black.velora.app \
    -AppleLanguages '(en)' -AppleLocale en_US "$(if [[ "$screen" == editor ]]; then echo -ShowEditor; else echo -ShowList; fi)"
  sleep 7
  xcrun simctl io "$device" screenshot "$out/memory-$screen.png"
done
