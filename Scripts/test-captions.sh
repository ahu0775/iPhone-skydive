#!/usr/bin/env bash
# Modified by f1owerain for iPhone-skydive. See CHANGELOG.md.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
model=(Examples/SharedBrand/SessionNote.swift Examples/CellUseDemo/{ReplyPipeline,CaptionTimeline}.swift)
swiftc -swift-version 6 -parse-as-library "${model[@]}" Tests/Captions/CaptionTests.swift -o "$tmp/check"
"$tmp/check"
xcrun --sdk iphoneos swiftc -swift-version 6 -typecheck -target arm64-apple-ios27.0 \
  -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" "${model[@]}" Examples/CellUseDemo/CallCaptions.swift \
  Examples/CellUseDemo/{SkydiveRenderer,TypingObservation}.swift \
  Examples/SharedBrand/SkydiveAttributes.swift \
  Examples/CellUseDemo/{SupportTrace,SessionActivity,SessionNotifications}.swift
echo "135 reminder picker and Live Activity iPhoneOS SDK typecheck passed"
echo "135 AVKit call view: iPhoneOS SDK typecheck passed"
if [[ "${SKYDIVE_CAPTION_PROBE:-0}" == 1 ]]; then
  python3 Scripts/test-caption-simulator.py "$tmp"
fi
