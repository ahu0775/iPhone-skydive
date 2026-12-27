#!/bin/bash
# Exercise the real Swift C-import thunks on a worker queue, like the Rust transport.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed '/#import "SkydiveAudio.h"/d' Examples/CellUseDemo/SkydiveBridge.h > "$tmp/bridge.h"
cat > "$tmp/worker.c" <<'C'
#include "bridge.h"
#include <dispatch/dispatch.h>
#include <stdatomic.h>
static atomic_int status;
static uint64_t active, ticket;
uint64_t skydive_keyboard_begin(void) {
    if (active) return 0;
    return active = ++ticket;
}
int32_t skydive_keyboard_status(uint64_t token) {
    return active && active == token ? (token == 1 ? 1 : token == 2 ? 2 : 3) : 0;
}
void skydive_keyboard_end(uint64_t token) { if (token == active) active = 0; }
uint64_t skydive_launch_begin(uint32_t target) { status = 0; return 1; }
uint64_t skydive_launch_begin_named(const uint8_t *name, size_t length) { return 0; }
uint64_t skyphone_stage_text(const uint8_t *bytes, size_t length) { status = 0; return length && bytes[0] != '!' ? 2 : 0; }
int32_t skydive_launch_poll(uint64_t id, bool clear) { return clear ? atomic_exchange(&status, -1) : status; }
int32_t skydive_launch_ms(uint64_t id, bool service) { return 0; }
bool skydive_launch_available(void) { return true; }
void skydive_watch_launch(uint64_t id, void (*callback)(uint64_t)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0), ^{
        status = 1;
        callback(id);
    });
}
bool skydive_track_key(uint64_t id, void (*callback)(uint64_t,bool)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0), ^{
        callback(id-1, false);
        callback(id, true);
    });
    return true;
}
void skydive_cancel_key(uint64_t id) {}
C
cat > "$tmp/check.swift" <<'SWIFT'
struct GlideError: Error { init(_ message: String) {} }
enum GlideReport {
    enum LinkPath { case serviceUnavailable,launchRejected,launchExpired,paired,launchTimeout,appNotMatched }
}
@main struct Check {
    @MainActor static func main() async throws {
        let keys = CallKeyboard()
        for (mode,sharing,outside) in [(PhoneTyping.system,true,true),(.background,false,true),(.background,true,false)] {
            keys.update(mode,sharing:sharing,outside:outside,now:1)
            precondition(keys.phase(now:1) == .off)
        }
        keys.update(.background,sharing:true,outside:true,now:1)
        precondition(keys.phase(now:1.4) == .opening)
        precondition(keys.phase(now:2.7) == .unavailable && skydive_keyboard_status(1) == 0)
        keys.update(.background,sharing:true,outside:true,now:3)
        precondition(keys.phase(now:3) == .unavailable) // no retry storm
        keys.update(.system,sharing:true,outside:true,now:4)
        keys.update(.background,sharing:true,outside:true,now:5)
        precondition(keys.phase(now:5.1) == .ready)
        keys.update(.background,sharing:true,outside:false,now:6)
        precondition(keys.phase(now:6) == .off && skydive_keyboard_status(2) == 0)
        keys.update(.background,sharing:true,outside:true,now:7)
        precondition(keys.phase(now:7) == .unavailable && skydive_keyboard_status(3) == 0)
        keys.update(.background,sharing:false,outside:true,now:8)
        precondition(keys.phase(now:8) == .off)
        print("Keyboard ownership, delayed setup, fallback, return and pause passed")
        for (input,mode,expected) in [("ab",PhoneTyping.background,"paste"),("ab",.system,"keys"),
                                     ("x",.background,"keys"),("你好🪂",.system,"paste"),("你好",.background,"paste"),
                                     ("!abc",.background,"keys"),("!你好",.background,"blocked")] {
            var ops: [String] = []
            do {
                try await PairedLauncher.sendText(input,mode:mode,paste:{ ops.append("paste") },direct:{ ops.append("keys") })
            } catch PairedLauncher.PasteError.unavailable { ops.append("blocked") }
            precondition(ops == [expected])
        }
        var attempts = 0
        do {
            try await PairedLauncher.sendText("ab",mode:.background,paste:{
                attempts += 1
                throw PairedLauncher.PasteError.unavailable
            },direct:{ fatalError("Must not replay a possible paste") })
            fatalError()
        } catch PairedLauncher.PasteError.unavailable { precondition(attempts == 1) }
        print("Whole text, safe pre-paste fallback and no ambiguous replay passed")
        let result = try await PairedLauncher().openApp(.clock) { true }
        precondition(result.0)
        for cancel in [false, true] {
            var called = false
            do {
                try await PairedLauncher.withStagedText("Test") {
                    precondition(skydive_launch_poll(2, false) == 1)
                    called = true
                    if cancel { throw CancellationError() }
                }
                precondition(!cancel)
            } catch is CancellationError { precondition(cancel) }
            precondition(called && skydive_launch_poll(2, false) == -1)
        }
        for _ in 0..<32 { try await KeyRelease.send {} }
        print("Background launch and key callbacks passed")
    }
}
SWIFT
clang -fblocks -c "$tmp/worker.c" -o "$tmp/worker.o"
swiftc -swift-version 6 -emit-module -emit-library -module-name CellUse Sources/CellUse/*.swift -o "$tmp/libCellUse.dylib" -emit-module-path "$tmp/CellUse.swiftmodule"
swiftc -swift-version 6 -O -I "$tmp" -L "$tmp" -lCellUse -Xlinker -rpath -Xlinker "$tmp" -import-objc-header "$tmp/bridge.h" Examples/SharedBrand/SessionNote.swift \
    Examples/CellUseDemo/{AppLink,ReplyPipeline,GlideCommands}.swift "$tmp/check.swift" "$tmp/worker.o" -o "$tmp/check"
"$tmp/check"
