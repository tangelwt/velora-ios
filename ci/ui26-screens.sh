#!/bin/bash
# Fresh, isolated iOS simulator. The only live service needed is the public catalog.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
mkdir -p "$1"
out=$(cd "$1" && pwd)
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
python3 ci/ui26-fixture.py
xcodebuild build -project Velora.xcodeproj -scheme Velora -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$temp/derived" \
  CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES ARCHS="$(uname -m)" -quiet
xcrun simctl list devices available -j > devices.json
read -r kind runtime < <(python3 - <<'PY'
import json
devices = json.load(open("devices.json"))["devices"]
choices = [(rt, d) for rt, group in devices.items() for d in group
           if ".iOS-" in rt and d["name"].startswith("iPhone")]
rt, device = max(choices, key=lambda pair: (pair[0], pair[1]["name"] in ["iPhone 16 Pro","iPhone 17 Pro"], pair[1]["name"]))
print(device["deviceTypeIdentifier"], rt)
PY
)
defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool NO
device=$(xcrun simctl create Velora26Check "$kind" "$runtime")
xcrun simctl bootstatus "$device" -b
app="$temp/derived/Build/Products/Debug-iphonesimulator/Velora.app"
xcrun simctl install "$device" "$app"
root=$(xcrun simctl get_app_container "$device" black.velora.app data)
file="$root/Documents/ui26.txt"
screenshot() { xcrun simctl io "$device" screenshot "$out/$1.png"; }
for screen in Clean Cold Chats Chat Back Keyboard Multiline Search Switches Ivy; do
  rm -f "$file"
  xcrun simctl launch --terminate-running-process "$device" black.velora.app \
    -AppleLanguages '(en)' -AppleLocale en_US "-$screen"
  for ((i=0;i<180;i++)); do
    if [[ -s "$file" ]]; then break; fi
    sleep 1
  done
  if [[ ! -s "$file" ]]; then
    screenshot "Timeout-$screen"
    echo "No result for $screen"; exit 1
  fi
  echo "$screen $(cat "$file")" | tee -a "$out/results.txt"
  sleep 3
  screenshot "$screen"
  if grep -q FAIL "$file"; then exit 1; fi
  if [[ $screen = Keyboard ]]; then
    xcrun simctl launch "$device" com.apple.Preferences
    sleep 3
    xcrun simctl launch "$device" black.velora.app
    sleep 3
    screenshot Return
  fi
done
python3 - "$out/results.txt" <<'PY'
import sys, re
s=open(sys.argv[1]).read()
r,a,e,f,d=map(int,re.search(r'roles=(\d+) active=(\d+) expected=(\d+) files=(\d+) decoded=(\d+)',s).groups())
assert r==a and e==f==d and d>0
assert f'Cold cached roles={r} files={f}' in s
assert 'switches=12 newDecodes=0 ' in s
PY
