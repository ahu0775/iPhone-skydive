#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
core=.build/devicehub/Packages/DeviceHubKit/Sources/DeviceHubCore
if [ ! -d "$core" ]; then
    python3 Scripts/bootstrap.py
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc -swift-version 6 -emit-module -emit-library -module-name DeviceHubCore "$core"/*.swift \
    -o "$tmp/libDeviceHubCore.dylib" -emit-module-path "$tmp/DeviceHubCore.swiftmodule"
swiftc -swift-version 6 -emit-module -emit-library -module-name CellUse Sources/CellUse/*.swift \
    -o "$tmp/libCellUse.dylib" -emit-module-path "$tmp/CellUse.swiftmodule"
cat > "$tmp/main.swift" <<'SWIFT'
import CellUse
import DeviceHubCore

let native = PixelSize(width: 1001, height: 2001)
let portrait = GlideScreenGeometry(nativePixels: native, orientation: .portrait)
let left = GlideScreenGeometry(nativePixels: native, orientation: .landscapeLeft)
let right = GlideScreenGeometry(nativePixels: native, orientation: .landscapeRight)
precondition(left != right && left.displayedPixels == right.displayedPixels)
precondition(left.matchesScreenshot(width: 2001, height: 1001))
precondition(!left.matchesScreenshot(width: 1001, height: 2001))

for (geometry, expected) in [
    (portrait, TargetPixelPoint(x: 250, y: 1500)),
    (left, TargetPixelPoint(x: 250, y: 500)),
    (right, TargetPixelPoint(x: 750, y: 1500))
] {
    let tap = try geometry.command(for: .tap(x: 0.25, y: 0.75))
    precondition(tap == .tap(expected))
}

@MainActor
func swipe(on geometry: GlideScreenGeometry, rotateAfterDown: Bool = false) async throws -> [DeviceCommand] {
    var visibleGeometry = geometry
    var sent = [DeviceCommand]()
    do {
        try await PhoneInputDelivery.deliver(
            .swipe(fromX: 0.25, fromY: 0.25, toX: 0.75, toY: 0.25, duration: 0.4),
            contextIsValid: { visibleGeometry == geometry },
            send: { sent.append(try geometry.command(for: $0)) },
            sleep: { _ in if rotateAfterDown { visibleGeometry = right } }
        )
        precondition(!rotateAfterDown)
    } catch PhoneInputDelivery.Failure.contextChanged {
        precondition(rotateAfterDown)
    }
    return sent
}

func touch(_ x: Double, _ y: Double, _ phase: TouchPhase) -> DeviceCommand {
    .touch(TouchCommand(contactID: 0, point: TargetPixelPoint(x: x, y: y), phase: phase))
}

let leftSwipe = try await swipe(on: left)
precondition(leftSwipe.count == 13)
precondition(leftSwipe.first == touch(750, 500, .began))
precondition(leftSwipe.last == touch(750, 1500, .ended))
let rightSwipe = try await swipe(on: right)
precondition(rightSwipe.count == 13)
precondition(rightSwipe.first == touch(250, 1500, .began))
precondition(rightSwipe.last == touch(250, 500, .ended))
let interrupted = try await swipe(on: left, rotateAfterDown: true)
precondition(interrupted == [touch(750, 500, .began), .releaseAllInput])
print("Portrait and landscape tap, swipe, and rotation cleanup checks passed")
SWIFT
swiftc -swift-version 6 -I "$tmp" -L "$tmp" -lCellUse -lDeviceHubCore -Xlinker -rpath -Xlinker "$tmp" \
    Examples/CellUseDemo/GlideScreenGeometry.swift "$tmp/main.swift" -o "$tmp/landscape"
"$tmp/landscape"
cat > "$tmp/main.swift" <<'SWIFT'
import CellUse
import DeviceHubCore
struct GlideError: Error { init(_ message: String) {} }

let inputs: [(LiveKey,UInt16,UInt8)] = [
    (.enter,0x28,0), (.backspace,0x2a,0), (.tab,0x2b,0), (.previousField,0x2b,2),
    (.escape,0x29,0), (.space,0x2c,0), (.left,0x50,0), (.right,0x4f,0),
    (.up,0x52,0), (.down,0x51,0), (.selectAll,0x04,8)
]
precondition(inputs.count == LiveKey.allCases.count)
for (key,usage,modifiers) in inputs {
    for phase in [InputPhase.press, .release] {
        let command = KeyCommand(key:key.phoneKey, phase:phase, modifiers:key.phoneModifiers)
        let translated = try NativeKeyboardMap.translate(command)
        precondition(translated.usage == usage && translated.modifiers.rawValue == modifiers && translated.phase == phase)
    }
}
for phase in [InputPhase.press,.release] {
    let chord = KeyCommand(key:.character("v"),phase:phase,modifiers:[.command])
    let translated = try NativeKeyboardMap.translate(chord)
    precondition(translated.usage == 0x19 && translated.modifiers.rawValue == 8 && translated.phase == phase)
}
var mappings: Set<Int> = []
for code in 32...126 {
    let character = Character(UnicodeScalar(code)!)
    let command = LiveText.Stroke.character(character).phoneCommand
    precondition(command == .keyTap(.character(character),modifiers:[]))
    let press = try NativeKeyboardMap.translate(KeyCommand(key:.character(character),phase:.press,modifiers:[]))
    let up = try NativeKeyboardMap.translate(KeyCommand(key:.character(character),phase:.release,modifiers:[]))
    precondition(press.usage == up.usage && press.modifiers == up.modifiers && up.phase == .release)
    precondition(press.modifiers.isEmpty || press.modifiers == .shift)
    precondition(mappings.insert(Int(press.usage)*256+Int(press.modifiers.rawValue)).inserted)
}
precondition(mappings.count == 95)
precondition(LiveText.Stroke.paste.phoneCommand == .keyTap(.character("v"),modifiers:[.command]))
print("135 native phone keyboard mapping and release edges passed")
print("135 95 distinct printable mappings and one paste chord passed")
SWIFT
swiftc -swift-version 6 -I "$tmp" -L "$tmp" -lCellUse -lDeviceHubCore -Xlinker -rpath -Xlinker "$tmp" \
    "$core/../DeviceHubTransport/NativeKeyboardMap.swift" Examples/CellUseDemo/{GlideCommands,PhoneKeys}.swift "$tmp/main.swift" -o "$tmp/phone-keys"
"$tmp/phone-keys"
