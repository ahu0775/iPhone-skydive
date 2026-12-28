// Modified by f1owerain for iPhone-skydive. See CHANGELOG.md.
import CoreGraphics
import CoreML
import Foundation
import Vision

// The input service only acknowledges transport. A text command needs separate
// post-write evidence. Use screenshots already available during sharing, never
// the contents of another app's accessibility fields. No images or readback
// strings leave this operation.
struct TypingObservation: Sendable {
    let sent: Date
    private(set) var last = Date.distantPast
    private(set) var attempts = 0
    static let scanLimit = 4
    private var lastScan = Date.distantPast

    init(sent: Date) { self.sent = sent }

    mutating func inspect(_ time: Date, changed: Int?) -> Bool {
        guard time > sent, time > last else { return false }
        last = time
        // A copy of the pre-input frame, a blinking caret, or an unchanged
        // frame 94 ms after key-up is not proof of input. Keep waiting.
        // Keep the first two opportunities responsive. Reserve the last two
        // for a delayed field update instead of using every scan on animation.
        guard let changed, changed > 0, attempts < Self.scanLimit,
              time.timeIntervalSince(lastScan) >= 0.16,
              attempts < 2 || time.timeIntervalSince(sent) >= (attempts == 2 ? 0.8 : 1.6)
        else { return false }
        lastScan = time
        attempts += 1
        return true
    }

    struct Line: Sendable {
        let text: String
        let y: CGFloat // normalized from the top
    }

    // Ignore both the keys and the clipboard/prediction strip immediately
    // above them. The original tap may have scrolled up when the IME opened.
    static func fieldLimit(keyboardTop: Double?, aspect: Double) -> CGFloat {
        guard let top = keyboardTop else { return 0.98 }
        return CGFloat(max(0,top - min(0.11,max(0.055,aspect * 0.14))))
    }

    static func matches(_ expected: String, before: [Line], after: [Line],
                        target: CGFloat?, limit: CGFloat = 0.98) -> Bool {
        let needle = expected.precomposedStringWithCanonicalMapping
        guard !needle.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return false }
        let focus = target.map { min($0,limit) }
        let address = needle.hasPrefix("https://") || needle.hasPrefix("http://")
        func occurrences(in lines: [Line]) -> Int {
            lines.reduce(into:0) { count, line in
                guard line.y > 0.025, line.y < limit,
                      focus.map({ abs($0 - line.y) <= 0.13 }) ?? true else { return }
                let body = line.text.precomposedStringWithCanonicalMapping
                if address {
                    // Never accept a partial address, another query or an
                    // autocomplete extension as the requested destination.
                    let shown = body.trimmingCharacters(in:.whitespacesAndNewlines)
                    if shown == needle { count += 1 }
                    else if let url = URLComponents(string:needle), url.host != nil,
                            url.query == nil, url.fragment == nil,
                            url.path == "" || url.path == "/" {
                        if url.path == "" ? shown == needle + "/" : shown + "/" == needle { count += 1 }
                    }
                } else {
                    count += body.components(separatedBy:needle).count - 1
                }
            }
        }
        return occurrences(in:after) > occurrences(in:before)
    }
}

actor TypingReader {
    enum Outcome: Int, Sendable {
        case unavailable, noText, notMatched, confirmed, stale
    }
    private(set) var outcome = Outcome.stale
    private var baseline: [TypingObservation.Line]?

    func confirms(_ expected: String, before: CGImage, after: CGImage, target: CGFloat?,
                  keyboardTop: Double? = nil) -> Bool {
        outcome = .stale
        guard before.width == after.width, before.height == after.height,
              !Task.isCancelled else { return false }
        let latin = expected.utf8.allSatisfy { $0 < 128 }
        if baseline == nil { baseline = lines(before,latin:latin) }
        guard let baseline, !Task.isCancelled, let updated = lines(after,latin:latin), !Task.isCancelled else {
            outcome = .unavailable
            return false
        }
        let limit = TypingObservation.fieldLimit(keyboardTop:keyboardTop,aspect:Double(after.width) / Double(after.height))
        let found = TypingObservation.matches(expected,before:baseline,after:updated,target:target,limit:limit)
        outcome = found ? .confirmed : (updated.isEmpty ? .noText : .notMatched)
        return found
    }

    private func lines(_ image: CGImage, latin: Bool) -> [TypingObservation.Line]? {
        autoreleasepool {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            let languages = latin ? ["en-US"] : ["zh-Hans","en-US"]
            if let available = try? request.supportedRecognitionLanguages() {
                let supported = languages.filter(available.contains)
                if !supported.isEmpty { request.recognitionLanguages = supported }
            }
            request.usesLanguageCorrection = false
            #if os(macOS) || targetEnvironment(simulator)
            // The test VM may expose no usable Metal accelerator. A real iPhone
            // retains the system's normal choice of accelerator.
            if let stages = try? request.supportedComputeStageDevices {
                for (stage,devices) in stages {
                    for device in devices {
                        if case .cpu = device {
                            request.setComputeDevice(device,for:stage)
                            break
                        }
                    }
                }
            }
            #endif
            do { try VNImageRequestHandler(cgImage:image,options:[:]).perform([request]) }
            catch { return nil }
            return request.results?.compactMap { observation in
                guard let candidate = observation.topCandidates(1).first, candidate.confidence >= 0.5 else { return nil }
                return TypingObservation.Line(text:candidate.string,y:1 - observation.boundingBox.midY)
            }
        }
    }
}

// Only retain a per-process fingerprint of an ambiguous write until refocus.
// The service cannot replay it with another command ID, or immediately submit it.
struct TypingHistory {
    private var unresolved: Int?
    private(set) var target: CGFloat?
    var canSubmit: Bool { unresolved == nil }
    func permits(_ text: String) -> Bool { unresolved != text.hashValue }
    mutating func attempted(_ text: String) { unresolved = text.hashValue }
    mutating func confirmed() { unresolved = nil }
    mutating func refocused(at y: CGFloat?) { target = y; unresolved = nil }
}

// Device, session, orientation and input revision are checked on every key.
// This additional local comparison covers a same-orientation app/page change.
// Only a tiny in-memory sample survives until the end of this one command.
// It is a conservative cancellation signal, never proof of field focus.
struct TypingPage {
    private static let width = 48, height = 80
    private let pixels: [UInt8]
    private var last: Date
    private var unchanged = true

    init?(image: CGImage, time: Date) {
        guard let first = Self.thumbnail(image) else { return nil }
        pixels = first
        last = time
    }

    mutating func accepts(_ image: CGImage, time: Date) -> Bool {
        guard unchanged, time >= last else { return false }
        if time == last { return true }
        last = time
        guard let current = Self.thumbnail(image) else { unchanged = false; return false }
        var different = 0
        let maximum = (Self.height - 8) * Self.width * 3 / 10
        for i in stride(from:4 * Self.width * 4,to:4 * Self.width * (Self.height - 4),by:4) {
            for channel in 0..<3 where abs(Int(current[i+channel]) - Int(pixels[i+channel])) > 48 {
                different += 1
                break
            }
            if different > maximum { unchanged = false; return false }
        }
        return true
    }

    private static func thumbnail(_ image: CGImage) -> [UInt8]? {
        var bytes = [UInt8](repeating:0,count:width * height * 4)
        let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data:buffer.baseAddress,width:width,height:height,
                bitsPerComponent:8,bytesPerRow:width * 4,space:CGColorSpaceCreateDeviceRGB(),
                bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
            return true
        }
        return ok ? bytes : nil
    }
}
