#!/usr/bin/env bash
# Guard against the space-kpop bug (2026-12-31): a StorySpace resource
# sitting in the repo but missing from the Xcode Resources phase is
# silently absent from the bundle, and the player falls back to
# something else (Sua's BGM became inaudible bar ambience).
#
# Fails when:
#   - a file in ChatXApp/iOSApp/Resources/StorySpace/ is not in the
#     pbxproj Resources build phase, or
#   - a `bundle:` reference in a bundled act JSON names a file that
#     exists in that directory but is not in Resources.
# Warns (does not fail) when a bundle: reference has no file yet.
# Per-option images are NOT bundle files: they live on the server
# (https://www.velora.black/portraits/story/<role>-opt-<id>.jpg)
# and pre-download at launch, so they never appear here.
set -u
cd "$(dirname "$0")/.."
PBX=Velora.xcodeproj/project.pbxproj
DIR=ChatXApp/iOSApp/Resources/StorySpace
fail=0

for f in "$DIR"/*; do
  n=$(basename "$f")
  if ! grep -q "$n in Resources" "$PBX"; then
    echo "FAIL: $n is in $DIR but not in Xcode Resources"
    fail=1
  fi
done

refs=$(grep -ho '"bundle:[^"]*"' \
  Packages/ChatXCore/Sources/ChatXCore/Resources/vivienne_217.json \
  Packages/ChatXCore/Sources/ChatXCore/Resources/sua_217.json \
  Packages/ChatXCore/Sources/ChatXCore/Resources/odette_last_minute.json \
  | sed 's/"bundle://; s/"//' | sort -u)
for n in $refs; do
  if [ -f "$DIR/$n" ]; then
    if ! grep -q "$n in Resources" "$PBX"; then
      echo "FAIL: bundle:$n exists on disk but is not in Xcode Resources"
      fail=1
    fi
  else
    echo "WARN: bundle:$n referenced by an act but file not shipped yet (player falls back to node picture)"
  fi
done

if [ "$fail" -ne 0 ]; then
  echo "StorySpace resource check FAILED"
  exit 1
fi
echo "StorySpace resource check OK"
