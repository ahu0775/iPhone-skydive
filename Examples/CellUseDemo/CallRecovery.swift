import Foundation

struct CallRecovery {
    var accepted = false
    private(set) var consecutive = 0

    static func permitsHangup(count: Int, hasQuestion: Bool, streaming: Bool,
                              muted: Bool, fresh: Bool) -> Bool {
        count == 1 && !hasQuestion && streaming && !muted && fresh
    }

    mutating func actionSucceeded() { consecutive = 0 }

    func actionRefused(_ event: [String:Any]) -> Bool {
        guard accepted else { return false }
        let detail = event["error"] as? [String:Any]
        let codes = [detail?["code"],event["code"],detail?["type"],event["error"] as? String]
            .compactMap { $0 as? String }
        let denied = ["safety_blocked","action_denied","content_policy_violation"]
        return codes.contains(where:denied.contains)
            && codes.allSatisfy { denied.contains($0) || $0 == "invalid_request_error" || $0 == "server_error" }
    }

    mutating func recover(_ event: [String:Any], checkingSafety: Bool) -> Bool {
        // Recovery keeps the current safety state intact. A transient fault
        // must never grant permission or replay a command.
        guard accepted else { return false }
        let detail = event["error"] as? [String:Any]
        let codes = [detail?["code"], event["code"], detail?["type"], event["error"] as? String]
            .compactMap { $0 as? String }
        // A more specific refusal must never be masked by a generic server error.
        let transient = ["server_error", "internal_error", "rate_limit_exceeded", "rate_limit_error"]
        // An invalid individual event has already failed. Never re-submit it.
        if !checkingSafety, codes.contains("invalid_event"),
           codes.allSatisfy({ $0 == "invalid_event" || $0 == "invalid_request_error" }) { return true }
        guard !codes.isEmpty, codes.allSatisfy(transient.contains) else { return false }
        if consecutive < Int.max { consecutive += 1 }
        return true
    }
}

// Both command and ink handlers use one ordered channel. Never block the
// next safety event while waiting for the minimum inter-message interval.
@MainActor final class CommandReplies {
    typealias Result = [String:Any]
    private var pending = [Result]()
    private var drain: Task<Void,Never>?
    private var generation = UUID()
    private var earliest = ContinuousClock.now
    private let send: ([Result]) -> Bool
    private let failed: () -> Void

    init(send: @escaping ([Result]) -> Bool, failed: @escaping () -> Void) {
        self.send = send
        self.failed = failed
    }

    func cancel() {
        generation = UUID()
        drain?.cancel()
        drain = nil
        pending.removeAll()
    }

    func append(_ result: Result) {
        guard pending.count < 1024 else { cancel(); failed(); return }
        pending.append(result)
        guard drain == nil else { return }
        let token = generation
        drain = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { if token == generation { drain = nil } }
            var missed = 0
            while !pending.isEmpty {
                if earliest > .now {
                    do { try await Task.sleep(until: earliest, clock: .continuous) }
                    catch { return }
                }
                guard !Task.isCancelled else { return }
                let batch = Array(pending.prefix(16))
                // sendData(false) did not accept this receipt. Keep it at the
                // head of the queue. Never retry the command that produced it.
                if send(batch) {
                    guard token == generation else { return }
                    pending.removeFirst(batch.count)
                    missed = 0
                    earliest = .now.advanced(by:.milliseconds(25))
                } else {
                    missed = min(6,missed+1)
                    if missed == 3 { failed() }
                    earliest = .now.advanced(by:.milliseconds(40 << (missed-1)))
                }
            }
        }
    }
}
