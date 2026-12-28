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
    private var lastScan = Date.distantPast

    init(sent: Date) { self.sent = sent }

    mutating func inspect(_ time: Date, changed: Int?) -> Bool {
        guard time > sent, time > last else { return false }
        last = time
        // A copy of the pre-paste frame, a blinking caret, or an unchanged
        // frame 94 ms after key-up is not proof of input. Keep waiting.
        guard let changed, changed > 0, attempts < 3,
              time.timeIntervalSince(lastScan) >= 0.16 else { return false }
        lastScan = time
        attempts += 1
        return true
    }

    struct Line: Sendable {
        let text: String
        let y: CGFloat // normalized from the top
    }

    static func matches(_ expected: String, before: [Line], after: [Line], target: CGFloat?) -> Bool {
        let needle = expected.precomposedStringWithCanonicalMapping
        guard !needle.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return false }
        func occurrences(in lines: [Line], near: CGFloat?) -> Int {
            lines.reduce(into:0) { count, line in
                guard line.y > 0.025, line.y < 0.98,
                      near.map({ abs($0 - line.y) <= 0.13 }) ?? true else { return }
                let body = line.text.precomposedStringWithCanonicalMapping
                count += body.components(separatedBy:needle).count - 1
            }
        }
        // Do not certify a previously visible suggestion, placeholder, or
        // unrelated change. A moved/hidden/masked field can stay unconfirmed.
        return occurrences(in:after,near:target) > occurrences(in:before,near:nil)
    }
}

actor TypingReader {
    enum Outcome: Int, Sendable {
        case unavailable, noText, notMatched, confirmed, stale
    }
    private(set) var outcome = Outcome.stale
    private var baseline: [TypingObservation.Line]?

    func confirms(_ expected: String, before: CGImage, after: CGImage, target: CGFloat?) -> Bool {
        outcome = .stale
        guard before.width == after.width, before.height == after.height,
              !Task.isCancelled else { return false }
        let latin = expected.utf8.allSatisfy { $0 < 128 }
        if baseline == nil { baseline = lines(before,latin:latin) }
        guard let baseline, !Task.isCancelled, let updated = lines(after,latin:latin), !Task.isCancelled else {
            outcome = .unavailable
            return false
        }
        let found = TypingObservation.matches(expected,before:baseline,after:updated,target:target)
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

// Only retain a per-process fingerprint of an ambiguous paste until refocus.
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
