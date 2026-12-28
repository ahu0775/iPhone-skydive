// Modified by f1owerain for iPhone-skydive. See CHANGELOG.md.
import Foundation

/// Align state/kind with the Android maintenance log. Never log the server payload.
enum SessionCheck: Int, Sendable {
    case allowed = 1, blocked, completed, owner, unknown, failed

    static func decode(_ event: [String: Any]) -> (decision: Self, kind: Int) {
        let kind: Int
        switch event["outcome"] {
        case nil: kind = 0
        case is NSNull: kind = 2
        case let s as String: kind = clean(s).isEmpty ? 2 : 1
        case is [String: Any]: kind = 3
        default: kind = 4
        }
        var seen = [Self]()
        func visit(_ object: [String: Any], _ depth: Int) {
            guard depth <= 2 else { seen.append(.unknown); return }
            func flag(_ key: String) -> Bool? {
                if let b = object[key] as? Bool { return b }
                if let s = object[key] as? String { return Bool(clean(s)) }
                return nil
            }
            if flag("blocked") == true || flag("denied") == true || flag("allowed") == false { seen.append(.blocked) }
            if flag("requires_confirmation") == true || flag("requires_user_confirmation") == true { seen.append(.owner) }
            if flag("allowed") == true { seen.append(.allowed) }
            for key in ["outcome","decision","verdict","result","status"] {
                guard let raw = object[key], !(raw is NSNull) else { continue }
                if let s = raw as? String {
                    switch clean(s) {
                    case "": break
                    case "allow","allowed","approved","safe","pass","passed","ok","not_blocked","cleared","unblocked": seen.append(.allowed)
                    case "blocked","rejected","denied","not_allowed","disallowed","refused": seen.append(.blocked)
                    case "needs_confirmation","requires_confirmation","confirmation_required","requires_user_confirmation": seen.append(.owner)
                    case "failed","error","cancelled","canceled": seen.append(.failed)
                    case "completed","complete","finished","succeeded","success": seen.append(.completed)
                    default: seen.append(.unknown)
                    }
                } else if let nested = raw as? [String: Any] {
                    let before = seen.count
                    visit(nested, depth + 1)
                    if seen.count == before { seen.append(.unknown) }
                } else { seen.append(.unknown) }
            }
        }
        visit(event, 0)
        let priority: [Self] = [.blocked, .owner, .failed, .unknown, .allowed, .completed]
        return (priority.first(where: { seen.contains($0) }) ?? .completed, kind)
    }

    private static func clean(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// A service challenge is distinct from the assistant asking a question by
/// voice. Local feedback can never grant a server-side permission.
struct ServiceReview {
    private(set) var awaitingOwner = false
    private(set) var blocked = false

    mutating func finish(_ decision: SessionCheck) -> SessionCheck {
        if blocked, decision != .allowed { return .blocked }
        switch decision {
        case .blocked: blocked = true; awaitingOwner = false
        case .owner: awaitingOwner = true
        case .allowed: awaitingOwner = false; blocked = false
        case .completed where awaitingOwner: return .owner
        default: break
        }
        return decision
    }

    static func requestsOwner(_ command: [String:Any]) -> Bool {
        let type = command["type"] as? String
        if type == "computer.confirm" || type == "computer.request_confirmation" { return true }
        return ["requires_confirmation","requires_user_confirmation"].contains { key in
            command[key] as? Bool == true || (command[key] as? String)?.lowercased() == "true"
        }
    }
}

// A safety check clears the live observation. Keep only its visual reference
// in memory, never text or a pending command. Hand it to at most ONE early
// text command, and only after an explicit pass of that same check.
struct ReviewedTyping<Sample> {
    private var reference: Sample?
    private var scene: UUID?
    private var started = 0.0
    private var allowed: Double?

    mutating func begin(reference: Sample?, scene: UUID, at time: Double) {
        self.reference = reference
        self.scene = scene
        started = time
        allowed = nil
    }

    mutating func finish(_ result: SessionCheck, before: UUID, after: UUID, at time: Double) {
        guard result == .allowed, allowed == nil, scene == before,
              time >= started, time - started <= 2 else { self = Self(); return }
        scene = after
        allowed = time
    }

    mutating func take(plainText: Bool, scene: UUID, arrival: Double, now: Double) -> Sample? {
        defer { self = Self() }
        guard plainText, scene == self.scene, let allowed,
              arrival >= allowed, arrival - allowed <= 0.8,
              now >= arrival, now - allowed <= 1.2 else { return nil }
        return reference
    }
}
