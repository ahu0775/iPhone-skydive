#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
swiftc -frontend -parse Examples/CellUseDemo/{GlideLive,GlideHome,SessionPromptView,PhoneReadiness,GlideAccount,AppLink,GlideCommands,SessionCheck,SessionPrompt,AudioHealth,CallRecovery,SkydiveRenderer,TypingObservation,SessionActivity,SessionNotifications,ReplyPipeline,PhoneKeys}.swift
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/check.swift" <<'SWIFT'
import CoreGraphics
import CoreText
import CoreVideo
import Foundation

@main struct Test {
    static func picture(_ change:Bool, row:Int = 0, status:Bool = false, green:Bool = false, spinner:Int = 0) -> CGImage {
        let c = CGContext(data:nil,width:64,height:128,bitsPerComponent:8,bytesPerRow:256,
                          space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(gray:0.5,alpha:1))
        c.fill(CGRect(x:0,y:0,width:64,height:128))
        if spinner > 0 {
            c.setFillColor(CGColor(gray:1,alpha:1))
            c.fill(CGRect(x:spinner,y:66,width:3,height:3))
        }
        if green {
            c.setFillColor(CGColor(red:0.1,green:0.85,blue:0.1,alpha:1))
            c.fill(CGRect(x:52,y:62,width:9,height:4))
        }
        if row > 0 {
            c.setFillColor(CGColor(gray:1,alpha:1))
            c.fill(CGRect(x:4,y:row,width:20,height:8))
        }
        if status {
            c.setFillColor(CGColor(gray:1,alpha:1))
            c.fill(CGRect(x:12,y:126,width:14,height:2))
        }
        if change {
            c.setFillColor(CGColor(gray:1,alpha:1))
            c.fill(CGRect(x:42,y:78,width:1,height:1))
        }
        return c.makeImage()!
    }
    static func inputImage(_ label:String) -> CGImage {
        let ctx = CGContext(data:nil,width:1100,height:510,bitsPerComponent:8,bytesPerRow:4400,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray:1,alpha:1))
        ctx.fill(CGRect(x:0,y:0,width:1100,height:510))
        ctx.setFillColor(CGColor(gray:0,alpha:1))
        let font = CTFontCreateWithName("Helvetica" as CFString,64,nil)
        let attrs:[NSAttributedString.Key:Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String):font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):CGColor(gray:0,alpha:1)
        ]
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x:50,y:250)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string:label,attributes:attrs)),ctx)
        return ctx.makeImage()!
    }
    static func testText() async {
        typealias Line = TypingObservation.Line
        let sent = Date(timeIntervalSince1970:100)
        var window = TypingObservation(sent:sent)
        precondition(!window.inspect(sent-0.01,changed:200))
        precondition(!window.inspect(sent+0.094,changed:0))
        precondition(!window.inspect(sent+0.05,changed:55))
        precondition(!window.inspect(sent+0.145,changed:nil))
        precondition(window.inspect(sent+0.28,changed:55))
        precondition(!window.inspect(sent+0.29,changed:12))
        precondition(window.inspect(sent+0.54,changed:12))
        precondition(window.inspect(sent+0.90,changed:1))
        precondition(!window.inspect(sent+1.25,changed:5))
        precondition(window.inspect(sent+1.65,changed:5))
        precondition(!window.inspect(sent+2.2,changed:5))
        for value in ["我能手动输入","Café","7","hello world","🪂"] {
            let label = Line(text:"Search",y:0.44)
            let typed = Line(text:value,y:0.45)
            precondition(TypingObservation.matches(value,before:[label],after:[typed],target:0.43))
            precondition(!TypingObservation.matches(value,before:[label],after:[label],target:0.43))
            precondition(!TypingObservation.matches(value,before:[typed],after:[typed],target:nil))
            precondition(!TypingObservation.matches(value,before:[],after:[typed],target:0.79))
            precondition(!TypingObservation.matches(value,before:[],after:[Line(text:"••••••",y:0.45)],target:nil))
            var history = TypingHistory()
            history.refocused(at:0.44)
            history.attempted(value)
            precondition(!history.canSubmit && !history.permits(value))
            history.refocused(at:0.6)
            precondition(history.canSubmit && history.permits(value))
            history.attempted(value)
            history.confirmed()
            precondition(history.canSubmit)
        }
        precondition(TypingObservation.matches("é",before:[],after:[Line(text:"e\u{301}",y:0.42)],target:nil))
        precondition(!TypingObservation.matches(" ",before:[],after:[Line(text:"a b",y:0.42)],target:nil))
        print("135 unchanged 94ms, delayed change, stale/hidden field, existing text and no duplicate submit passed")
        let url = "https://example.test/"
        let limit = TypingObservation.fieldLimit(keyboardTop:0.667,aspect:0.46)
        precondition(limit > 0.58 && limit < 0.627)
        let field = Line(text:"https://example.test",y:0.537)
        let candidate = Line(text:url,y:0.627)
        let prior = Line(text:"Search",y:0.537)
        for y: CGFloat? in [nil,0.54,0.84] {
            precondition(!TypingObservation.matches(url,before:[prior],after:[prior,candidate],target:y,limit:limit))
            precondition(TypingObservation.matches(url,before:[prior],after:[field,candidate],target:y,limit:limit))
            precondition(!TypingObservation.matches(url,before:[field],after:[field,candidate],target:y,limit:limit))
            precondition(!TypingObservation.matches(url,before:[],after:[Line(text:url+"x",y:0.54)],target:y,limit:limit))
        }
        precondition(!TypingObservation.matches("https://example.test/path/",before:[],
                     after:[Line(text:"https://example.test/path",y:0.54)],target:0.55))
        let first = picture(false)
        var page = TypingPage(image:first,time:sent)!
        precondition(page.accepts(first,time:sent))
        precondition(page.accepts(picture(true),time:sent+0.1))
        precondition(!page.accepts(inputImage("Different Page"),time:sent+0.2))
        precondition(!page.accepts(first,time:sent+0.3))
        var stale = TypingPage(image:first,time:sent)!
        precondition(!stale.accepts(first,time:sent-1))
        print("135 field-only URL receipt, clipboard strip exclusion and page change checks passed")
        // Also run Vision itself, separately from deterministic matching tests.
        let reader = TypingReader()
        let old = inputImage("Search")
        let typed = inputImage("Alpine River")
        let unchanged = await reader.confirms("Alpine River",before:old,after:old,target:0.5)
        precondition(!unchanged)
        let visible = await reader.confirms("Alpine River",before:old,after:typed,target:0.5)
        let diagnostic = await reader.outcome
        if visible {
            precondition(diagnostic == .confirmed)
            print("135 Vision synthetic field readback passed")
        } else {
            print("135 Vision synthetic status",diagnostic)
            // A missing host inference engine must never generate a positive
            // receipt. An available engine that misreads our example is a failure.
            precondition(diagnostic == .unavailable)
        }
    }
    static func testRows() {
        for light in [false,true] {
            for staggered in [false,true] {
                let bounds = ScreenSample.keyboardRows(width:720,height:1560) { x,y in
                    let blank = light ? 210 : 38
                    let key = light ? 252 : 88
                    if (980..<1052).contains(y) { return (x+5)%72 < 10 ? blank : key }
                    if (1074..<1146).contains(y) { return (x+(staggered ? 41 : 5))%72 < 10 ? blank : key }
                    return blank
                }
                precondition(bounds == nil || bounds?.contains(0.4) == false)
                precondition((bounds?.contains(0.701) == true) == staggered)
            }
        }
        precondition(ScreenSample.keyboardRows(width:600,height:1200) { _,_ in 125 } == nil)
        print("135 light/dark keyboard bands, regular grid and blank exclusions passed")
    }
    static func main() async {
        testRows()
        await testText()
        let renderer = SkydiveRenderer(width:64,height:128)
        let t = Date()
        var pacing = ScreenPacing()
        for i in 0..<3 {
            precondition(pacing.shouldRender(t+Double(i)*0.15,urgent:false))
            pacing.rendered(duplicate:true)
        }
        precondition(!pacing.shouldRender(t+0.35,urgent:false))
        precondition(pacing.shouldRender(t+0.45,urgent:false))
        precondition(pacing.shouldRender(t+0.5,urgent:true))
        precondition(!pacing.shouldRender(t+0.5,urgent:true))
        precondition(pacing.shouldRender(t+0.51,urgent:true))
        pacing.rendered(duplicate:false)
        for i in 1...90 {
            precondition(pacing.shouldRender(t+0.51+Double(i)/120,urgent:false))
            pacing.rendered(duplicate:false)
        }
        let first = await renderer.prepare(picture(false),time:t,compareWith:nil)
        precondition(first?.duplicate == false)
        let repeatFrame = await renderer.prepare(picture(false),time:t+0.1,compareWith:t)
        precondition(repeatFrame?.duplicate == true)
        let status = await renderer.prepare(picture(false,status:true),time:t+0.15,compareWith:t)
        precondition(status?.duplicate == true)
        let changed = await renderer.prepare(picture(true),time:t+0.2,compareWith:t)
        precondition(changed?.duplicate == false)
        let forced = await renderer.prepare(picture(true),time:t+0.3,compareWith:nil)
        precondition(forced?.duplicate == false)
        let stale = await renderer.prepare(picture(true),time:t+0.4,compareWith:t)
        precondition(stale?.duplicate == false)
        let lift = t+1
        let baseline = await renderer.prepare(picture(false,row:30),time:lift,compareWith:nil)!
        let same = await renderer.prepare(picture(false,row:30),time:lift+0.1,compareWith:nil)!
        let otherPage = await renderer.prepare(picture(false,row:50),time:lift+0.2,compareWith:nil)!
        precondition(same.sample.matchesReviewedInput(baseline.sample))
        precondition(!otherPage.sample.matchesReviewedInput(baseline.sample))
        precondition(!ScreenSample().matchesReviewedInput(baseline.sample))
        precondition(!baseline.sample.matchesReviewedInput(ScreenSample()))
        precondition(!first!.sample.matchesReviewedInput(first!.sample))
        print("Reviewed input: new matching screen, switched, empty and blank screens passed")
        var list = ScreenConfirmation(before:baseline.sample,kind:.scroll)
        for x in [30,35] {
            let frame = await renderer.prepare(picture(false,row:30,spinner:x),time:lift+Double(x),compareWith:nil)!
            precondition(!list.accepts(frame.sample,at:lift+Double(x)))
        }
        precondition(list.unchanged)
        for kind in [ScreenConfirmation.Kind.launch, .tap, .navigation, .scroll] {
            var gate = ScreenConfirmation(before:baseline.sample,kind:kind)
            // Identical captures, a status-only update and a blank loading
            // view must never unblock input, even after the old timeout.
            for (delay,row) in [(0.01,30),(0.11,30),(0.21,30),(0.31,0),(2.1,0),(2.2,30)] {
                let screen = await renderer.prepare(picture(false,row:row,status:true),time:lift+delay,compareWith:nil)!
                precondition(!gate.accepts(screen.sample,at:lift+delay))
            }
            precondition(!gate.unchanged)
            precondition(!gate.accepts(baseline.sample,at:lift+2.21))
            precondition(gate.unchanged)
            precondition(gate.needsRecovery == (kind == .launch))
            gate.captureInterrupted()
            precondition(!gate.unchanged)
            for (delay,row,accepted) in [(2.3,50,false),(2.59,80,false),(2.59,80,false),(2.61,80,true)] {
                let screen = await renderer.prepare(picture(false,row:row),time:lift+delay,compareWith:nil)!
                precondition(gate.accepts(screen.sample,at:lift+delay) == accepted)
                precondition(!gate.unchanged)
            }
            let next = await renderer.prepare(picture(false,row:50),time:lift+3,compareWith:nil)!
            gate.captureInterrupted()
            precondition(gate.needsRecovery)
            precondition(!gate.accepts(next.sample,at:lift+3))
            gate.captureInterrupted()
            precondition(!gate.accepts(next.sample,at:lift+4))
            precondition(gate.accepts(next.sample,at:lift+4.2))
        }
        let tick = t+5
        _ = await renderer.prepare(picture(false),time:tick,compareWith:nil)
        let point = CGPoint(x:0.88,y:0.5)
        let toggle = await renderer.prepare(picture(false,green:true),time:tick+0.2,compareWith:nil,tapTarget:point,reference:tick)
        precondition(toggle?.switchChanged == true)
        let unchanged = await renderer.prepare(picture(false,green:true),time:tick+0.4,compareWith:nil,tapTarget:point,reference:tick+0.2)
        precondition(unchanged?.switchChanged == false)
        let shifted = await renderer.prepare(picture(false,row:20),time:tick+0.6,compareWith:nil,tapTarget:point,reference:tick+0.4)
        precondition(shifted?.switchChanged == false)
        let unrelated = await renderer.prepare(picture(false,row:20,green:true),time:tick+0.8,compareWith:nil,tapTarget:CGPoint(x:0.88,y:0.3),reference:tick+0.6)
        precondition(unrelated?.switchChanged == false)
        print("Local switch change, unchanged view, scroll and unrelated switch passed")
        print("Stale frames, loading screens, motion and immediate stable change passed")
        print("Frame pool, identical screen, single-pixel change, forced update and stale reference passed")
    }
}
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/SkydiveRenderer.swift Examples/CellUseDemo/TypingObservation.swift "$tmp/check.swift" -o "$tmp/check"
"$tmp/check"
