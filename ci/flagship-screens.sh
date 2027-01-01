#!/bin/bash
# Run on a Mac with the iOS Simulator. This copy has no live account or network requests.
set -euo pipefail
if [[ "${GITHUB_REF_NAME:-}" == codex/space-choice-simulator* ]]; then
  exec bash ci/space-probe/run.sh "$1"
fi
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
cat ci/FlagshipFixture.swift >> ChatXApp/iOSApp/Features/GlobalCompanion/GlobalCompanionPrototypeView.swift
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
device=$(xcrun simctl create VeloraFlagshipCheck "$kind" "$runtime")
xcrun simctl bootstatus "$device" -b
app="$temp/derived/Build/Products/Debug-iphonesimulator/Velora.app"
xcrun simctl install "$device" "$app"
xcrun swiftc ci/CheckSpaceScreen.swift -o "$temp/check-screen"
data=$(xcrun simctl get_app_container "$device" black.velora.app data)
for screen in VivienneRefresh VivienneOpening ViviennePublicEnd ViviennePrivateEnd SuaOpening SuaPublic SuaPrivate OdetteOpening OdettePublic OdettePrivate OdettePublicEnd OdettePrivateEnd Surfaces Consent; do
  launch=$(xcrun simctl launch --terminate-running-process "$device" black.velora.app \
    -AppleLanguages '(en)' -AppleLocale en_US "-$screen")
  marker="$data/Documents/ready-$screen"
  if [[ "$screen" == VivienneRefresh ]]; then
    marker="$data/Documents/space-refresh-ok"
  fi
  pid=${launch##*: }
  for attempt in {1..60}; do
    [[ -f "$marker" ]] && break
    kill -0 "$pid" 2>/dev/null || break
    sleep 1
  done
  if [[ ! -f "$marker" ]]; then
    echo "Velora did not reach $screen ($launch)" >&2
    exit 1
  fi

  # SwiftUI onAppear may precede the first frame. Reject blank simulator
  # captures even when the app process is alive.
  png="$out/flagship-$screen.png"
  rendered=false
  for attempt in {1..5}; do
    sleep 3
    if ! kill -0 "$pid" 2>/dev/null; then
      echo "Velora exited while opening $screen ($launch)" >&2
      exit 1
    fi
    xcrun simctl io "$device" screenshot "$png"
    if "$temp/check-screen" "$png"; then
      rendered=true
      break
    fi
  done
  if [[ "$rendered" != true ]]; then
    echo "No rendered content for $screen" >&2
    exit 1
  fi
done
