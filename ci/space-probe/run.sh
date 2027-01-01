#!/bin/bash
# Test-only branch. Reuse the previous simulator build's dependency cache.
set -euo pipefail
out=$1
mkdir -p "$out"
temp=$(mktemp -d)
device=""
cleanup() {
    if [[ -n "$device" ]]; then
        xcrun simctl shutdown "$device" || true
        xcrun simctl delete "$device" || true
    fi
}
trap cleanup EXIT
if [[ "${GITHUB_ACTIONS:-}" != true ]]; then
    git archive HEAD | tar -xf - -C "$temp"
    cd "$temp"
fi
xcrun simctl list devices available -j > "$temp/devices.json"
read -r kind runtime < <(python3 - "$temp/devices.json" <<'PY'
import json,sys
devices=json.load(open(sys.argv[1]))['devices']
rt,d=max(((rt,d) for rt,g in devices.items() for d in g if '.iOS-' in rt and d['name'].startswith('iPhone')),key=lambda x:(x[0],'Pro' in x[1]['name'],'Max' not in x[1]['name']))
print(d['deviceTypeIdentifier'],rt)
PY
)
device=$(xcrun simctl create SpaceWalk "$kind" "$runtime")
echo "SpaceWalk simulator: $kind $runtime"
xcrun simctl boot "$device"
gem install --user-install --no-document xcodeproj --version 1.27.0
mkdir -p ci/space-probe/data
python3 ci/space-probe/cases.py ci/space-probe/data
cp ci/space-probe/Probe.swift ChatXApp/iOSApp/ChatXApp.swift
ruby ci/space-probe/target.rb
xcrun simctl bootstatus "$device" -b
set +e
xcodebuild test -project Velora.xcodeproj -scheme SpaceWalk -configuration Debug \
    -destination "platform=iOS Simulator,id=$device" -derivedDataPath "${RUNNER_TEMP:-$temp}/VeloraSimulatorDerivedData" \
    -resultBundlePath "$temp/Walk.xcresult" -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1 \
    ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO 2>&1 | tee "$temp/test.log" | grep -E 'error:|SPACE_TAP |SPACE_CHECK |Test [Cc]ase|TEST (SUCCEEDED|FAILED)|Test Suite|Failed to|timed out'
rc=${PIPESTATUS[0]}
set -e
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    { echo "### UI assertions (xcodebuild exit $rc)"; grep 'SPACE_CHECK ' "$temp/test.log" || true; } >> "$GITHUB_STEP_SUMMARY"
fi
if [[ $rc != 0 ]]; then
    tail -45 "$temp/test.log"
    grep -A2 'SPACE_CHECK .* FAIL' "$temp/test.log" | head -30 || true
fi
xcrun xcresulttool export attachments --path "$temp/Walk.xcresult" --output-path "$temp/shots"
python3 - "$temp/shots" "$out" <<'PY'
import sys,json,pathlib,shutil,re
src,dst=map(pathlib.Path,sys.argv[1:])
for t in json.loads((src/'manifest.json').read_text()):
 for a in t['attachments']:
  name=a.get('suggestedHumanReadableName','')
  if not re.match(r'^(vivienne|sua|odette)-',name):continue
  path=src/a['exportedFileName']
  file=dst/(re.sub('[^A-Za-z0-9_.-]','_',name.split('_')[0]).split('.png')[0]+'.png')
  if path.suffix=='.png':shutil.copy(path,file)
  else:
   import subprocess
   subprocess.run(['sips','-s','format','png',str(path),'--out',str(file)],check=True,stdout=subprocess.DEVNULL)
print('Captured',len(list(dst.glob('*.png'))),'frames')
PY
# Upload evidence even when an individual UI assertion failed.
if [[ $rc != 0 ]]; then
    echo "::warning::SpaceWalk reported failures ($rc). Inspect the per-episode results and screenshots."
    grep -q 'SPACE_CHECK ' "$temp/test.log" || exit "$rc"
fi
