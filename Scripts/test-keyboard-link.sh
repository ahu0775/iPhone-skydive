#!/bin/bash
# Modified by f1owerain for iPhone-skydive. See CHANGELOG.md.
# Link against the same headers and packaged slices as the app. Do not
# execute these binaries or inspect unrelated LLVM bitcode in the archive.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed '/#import "SkydiveAudio.h"/d' Examples/CellUseDemo/SkydiveBridge.h > "$tmp/bridge.h"
cat > "$tmp/check.c" <<'C'
#include "bridge.h"
static void completion(uint64_t token, bool success) { (void)token; (void)success; }
int main(void) {
    const uint8_t sample[] = { 65, 66 };
    uint64_t token = skyphone_stage_text(sample, sizeof(sample));
    int32_t status = skydive_launch_poll(token, false);
    if (skydive_track_key(token, completion)) skydive_cancel_key(token);
    skydive_invalidate_keys();
    (void)skydive_launch_poll(token, true);
    return status;
}
C
framework=.build/glide-pairing/Rust/Artifacts/DeviceHubFFI.xcframework
link_keyboard() {
    local sdk="$1" floor="$2" slice="$3"
    xcrun --sdk "$sdk" clang -arch arm64 "$floor" -Wall -Wextra -Werror \
      "$tmp/check.c" "$framework/$slice/libdevice_hub_ffi.a" -o "$tmp/check-$sdk"
    test -s "$tmp/check-$sdk"
}
link_keyboard iphoneos -miphoneos-version-min=27.0 ios-arm64
link_keyboard iphonesimulator -mios-simulator-version-min=27.0 ios-arm64-simulator
echo "Native keyboard exports passed for both Apple targets"
