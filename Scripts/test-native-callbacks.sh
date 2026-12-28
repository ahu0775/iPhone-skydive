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
void skydive_invalidate_keys(void) {}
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
        for input in ["ab","x"," ","你好🪂","e\u{301}", "001199", String(repeating:"🪂",count:1024)] {
            var attempts = 0
            try await PairedLauncher.withStagedText(input) {
                attempts += 1
                try await KeyRelease.send {}
                try await Task.sleep(for:.milliseconds(10))
                precondition(skydive_launch_poll(2,false) == 1)
            }
            precondition(attempts == 1 && skydive_launch_poll(2,false) == -1)
        }
        for input in ["","a\r","!denied","!失败",String(repeating:"a",count:4097)] {
            do {
                try await PairedLauncher.withStagedText(input) { fatalError("Unexpected paste") }
                fatalError("Unexpected acceptance")
            } catch {}
        }
        var attempts = 0
        do {
            try await PairedLauncher.withStagedText("ab") {
                attempts += 1
                throw PairedLauncher.PasteError.unavailable
            }
            fatalError()
        } catch PairedLauncher.PasteError.unavailable { precondition(attempts == 1) }
        precondition(skydive_launch_poll(2,false) == -1)
        print("135 one paste per request, no key fallback, keep staging until observed, cancel and no replay passed")
        let printable = String((32...126).map { Character(UnicodeScalar($0)!) })
        for input in ["!clipboard-disabled","https://test.example/Ab?x=1&y=Two#top","007"," ","X",printable] {
            var native = "", starts = 0, observations = 0
            try await BackgroundText.write(input,valid:{ true },started:{ route in
                starts += 1
                precondition(route == .native)
            },send:{ stroke in
                guard case .character(let letter) = stroke else { fatalError("ASCII used clipboard") }
                native.append(letter)
            },observe:{
                observations += 1
                return native == input
            })
            precondition(native == input && starts == 1 && observations == 1)
        }
        for input in ["中","e\u{301}","012中文+EN🪂",String(repeating:"🪂",count:1024)] {
            var commands: [LiveText.Stroke] = []
            try await BackgroundText.write(input,valid:{ true },started:{ precondition($0 == .paste) },
                send:{ commands.append($0) },observe:{ skydive_launch_poll(2,false) == 1 })
            precondition(commands == [.paste] && skydive_launch_poll(2,false) == -1)
        }
        for input in ["","!中文","a\tb","a\nb","a\u{2029}",String(repeating:"a",count:4097)] {
            do {
                try await BackgroundText.write(input,valid:{ true },send:{ _ in fatalError() },observe:{ fatalError() })
                fatalError("invalid or rejected text")
            } catch {}
        }
        for reason in ["focus","page","cancel","key","unconfirmed","expired"] {
            var count = 0, observations = 0
            do {
                try await BackgroundText.write("abcd",valid:{ reason != "expired" && (reason != "focus" || count < 2) },
                    samePage:{ reason != "page" || count < 2 },send:{ stroke in
                        guard case .character = stroke else { fatalError("unexpected retry") }
                        count += 1
                        if count == 2 {
                            if reason == "key" { throw GlideError("write rejected") }
                            if reason == "cancel" { throw CancellationError() }
                        }
                    },observe:{
                        observations += 1
                        return false
                    })
                fatalError()
            } catch {
                precondition(count == (reason == "expired" ? 0 : (reason == "unconfirmed" ? 4 : 2)))
                precondition(observations == (reason == "unconfirmed" ? 1 : 0))
            }
        }
        for changed in [true,false] {
            var sends = 0
            do {
                try await BackgroundText.write("中文🪂",valid:{ true },samePage:{ !changed },
                    send:{ _ in sends += 1 },observe:{ false })
                fatalError()
            } catch {
                precondition(sends == (changed ? 0 : 1) && skydive_launch_poll(2,false) == -1)
            }
        }
        print("135 native ASCII, one mixed paste, focus, page, cancellation and partial write checks passed")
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
