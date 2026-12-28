import Foundation

struct InkCommand: Equatable, Sendable {
    let id: String
    let isClear: Bool
    let note: SessionNote?
}

// Only a label begin can create a draft. Deltas never reach input, history,
// speech, receipts or notifications. Never accept arbitrary command fields.
enum CaptionFragment: Equatable, Sendable {
    case begin(String, String), append(String, String), cancel(String)

    static func decode(_ item: [String:Any]) -> Self? {
        guard let id = item["command_id"] as? String, !id.isEmpty, id.utf8.count <= 256 else { return nil }
        switch item["op"] as? String {
        case "begin":
            guard item["command_type"] as? String == "computer.label" else { return nil }
            let initial = (item["preview"] as? [String:Any])?["text"] as? String ?? ""
            return .begin(id, String(initial.prefix(4096)))
        case "delta":
            guard item["field"] == nil || item["field"] as? String == "text",
                  let text = item["append"] as? String else { return nil }
            return .append(id, String(text.prefix(4096)))
        case "cancel", "cancelled": return .cancel(id)
        default: return nil
        }
    }
}

enum FastFeedback: Equatable, Sendable {
    case preview([CaptionFragment])
    case label(SessionNote)
    case ignore
    case inkBatch([InkCommand])
}

// Deterministic priority and anti-clobber state machine for Dynamic Island updates.
// Replies preempt in-flight low-priority waveform/progress updates immediately and
// hold waveform updates quiet so iOS does not collapse or throttle expanded alerts.
struct IslandDispatchState: Sendable {
    static let alertHoldDuration: Double = 4.0

    private(set) var isBackgrounded = false
    private(set) var pendingReply: SessionNote?
    private(set) var inFlight = false
    private(set) var pendingIsAlert = false
    private(set) var generation: UInt64 = 0
    private(set) var alertHoldUntil: Double = -Double.infinity

    mutating func setBackgrounded(_ value: Bool) {
        isBackgrounded = value
    }

    func isReplyProtected(now: Double, feedback: SessionNote?) -> Bool {
        pendingReply != nil || feedback?.needsAlert == true || now < alertHoldUntil
    }

    func canPublishWaveform(now: Double, feedback: SessionNote?, sharingActive: Bool) -> Bool {
        sharingActive && isBackgrounded && !inFlight && !isReplyProtected(now: now, feedback: feedback)
    }

    mutating func enqueueReply(
        _ note: SessionNote,
        now: Double
    ) -> (preemptNonAlert: Bool, startLoop: Bool, generation: UInt64) {
        alertHoldUntil = max(alertHoldUntil, now + Self.alertHoldDuration)
        pendingReply = note
        if inFlight && pendingIsAlert {
            return (false, false, generation)
        }
        let preempt = inFlight && !pendingIsAlert
        generation &+= 1
        inFlight = true
        pendingIsAlert = true
        return (preempt, true, generation)
    }

    mutating func scheduleNonAlert() -> (startLoop: Bool, generation: UInt64) {
        guard !inFlight else { return (false, generation) }
        generation &+= 1
        inFlight = true
        pendingIsAlert = false
        return (true, generation)
    }

    mutating func takeNextReply() -> SessionNote? {
        guard let next = pendingReply else {
            pendingIsAlert = false
            return nil
        }
        pendingReply = nil
        pendingIsAlert = true
        return next
    }

    mutating func didFinishAlert(now: Double) {
        alertHoldUntil = max(alertHoldUntil, now + Self.alertHoldDuration)
    }

    mutating func finishLoop(generation: UInt64) {
        guard self.generation == generation else { return }
        inFlight = false
        pendingIsAlert = false
    }

    mutating func clearAlertState() {
        pendingReply = nil
        alertHoldUntil = -Double.infinity
    }

    mutating func resetSession() {
        pendingReply = nil
        alertHoldUntil = -Double.infinity
        inFlight = false
        pendingIsAlert = false
        generation &+= 1
    }
}

// New selections take precedence over 134's "session notifications" toggle.
// A person who disabled banners must not receive them after an update.
enum ReminderMode: String, CaseIterable, Sendable {
    case automatic, island, banner, quiet
    static let key = "skydive.session.reminderMode.v1"
    static let oldKey = "skyphone.alwaysNotify"

    static func resolve(_ stored: String, wasEnabled: Bool) -> Self {
        Self(rawValue:stored) ?? (wasEnabled ? .automatic : .island)
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        resolve(defaults.string(forKey:key) ?? "",wasEnabled:defaults.object(forKey:oldKey) as? Bool ?? true)
    }

    var title: String {
        switch self {
        case .automatic: "灵动岛优先"
        case .island: "仅灵动岛"
        case .banner: "仅通知横幅"
        case .quiet: "不弹出"
        }
    }

    var canUseBanner: Bool { self == .automatic || self == .banner }
    var detail: String {
        switch self {
        case .automatic: "先请求灵动岛提醒。无法使用实时活动时，才尝试发一条通知横幅。"
        case .island: "只通过实时活动提示。如果无法使用，可回到应用查看。"
        case .banner: "只发通知横幅。灵动岛保留通话状态，不显示答复正文。"
        case .quiet: "不发会话横幅，也不展开灵动岛。通话状态、语音和已开启的字幕小窗保留。"
        }
    }
}

enum ReminderRoute: Equatable, Sendable {
    case none, island, banner, unread

    // A single decision replaces independent banner and ActivityKit flags.
    // A successful ActivityKit submission does not tell us if iOS expanded it.
    // Never guess based on a timer and send a second alert.
    static func choose(_ note: SessionNote, mode: ReminderMode, backgrounded: Bool,
                       canShowBanner: Bool, tryIsland: () -> Bool) -> Self {
        guard note.needsAlert, backgrounded, mode != .quiet else { return .none }
        if mode != .banner, tryIsland() { return .island }
        if mode.canUseBanner && canShowBanner { return .banner }
        return .unread
    }
}

// Delay only the local input fallback. A real reply, owner question, new
// action or lifecycle transition invalidates this ticket immediately.
struct InputNotice: Sendable {
    static let delay: Duration = .milliseconds(4500)
    private var ticket: UUID?
    private var deliveredUntil = -Double.infinity

    // A slow assistant response can arrive after the local hint has already
    // gone to the system. Coalesce the first ordinary answer while that hint
    // is still expanded, never a voice confirmation or a new action.
    mutating func delivered(at now: Double) {
        deliveredUntil = now + IslandDispatchState.alertHoldDuration
    }

    mutating func coalesces(_ note: SessionNote, at now: Double) -> Bool {
        guard note.needsAlert else { return false }
        defer { deliveredUntil = -Double.infinity }
        return !note.isVoiceQuestion && now < deliveredUntil
    }

    mutating func reserve() -> UUID {
        let id = UUID()
        ticket = id
        return id
    }

    mutating func cancel() {
        ticket = nil
        deliveredUntil = -Double.infinity
    }

    mutating func take(_ id: UUID) -> Bool {
        guard id == ticket else { return false }
        ticket = nil
        return true
    }
}

enum ReplyPipeline {
    static func receive(_ entry: SavedReply, into items: inout [SavedReply], persist: ([SavedReply]) -> Void) {
        // The command layer already filters replayed IDs. A new question can
        // legitimately have the same answer, even within a few seconds.
        guard !items.contains(where: { $0.id == entry.id }) else { return }
        _ = SavedReply.insert(entry,into:&items)
        persist(items)
    }

    // Classify pure feedback messages off the main actor so Dynamic Island replies
    // and progress labels never wait behind screen-settle or app-launch commands.
    // Returns nil for any message that must stay on the ordered command stream.
    static func extractFastFeedback(from data: Data) -> FastFeedback? {
        guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = event["type"] as? String else { return nil }
        if type == "computer.label.updated" {
            if let note = SessionNote.label(event) { return .label(note) }
            return .ignore
        }
        guard type == "computer.commands",
              let rawUpdates = event["updates"] as? [[String: Any]] else { return nil }
        let ready = rawUpdates.filter { $0["op"] as? String == "ready" }
        if ready.isEmpty {
            let fragments = rawUpdates.compactMap(CaptionFragment.decode)
            return fragments.isEmpty ? .ignore : .preview(fragments)
        }
        // Keep interleaved begin/ready/delta updates together in command order.
        guard ready.count == rawUpdates.count else { return nil }
        var commands = [InkCommand]()
        commands.reserveCapacity(ready.count)
        for item in ready {
            guard let id = item["command_id"] as? String, !id.isEmpty,
                  let body = item["command"] as? [String: Any],
                  let kind = body["type"] as? String else { return nil }
            if kind == "computer.ink" || kind == "computer.label" {
                commands.append(InkCommand(id: id, isClear: false, note: SessionNote.ink(body)))
            } else if kind == "computer.annotations.clear" {
                commands.append(InkCommand(id: id, isClear: true, note: nil))
            } else {
                return nil
            }
        }
        return .inkBatch(commands)
    }

    // Returns true when the next unprocessed ready command in the same batch is
    // a computer.ink reply fragment that should coalesce into the current reply.
    static func nextInkCoalesces(
        in updates: [[String: Any]],
        after index: Int,
        receipts: [String: [String: Any]],
        allowed: Bool
    ) -> Bool {
        guard allowed else { return false }
        var nextIndex = index + 1
        while nextIndex < updates.count {
            let next = updates[nextIndex]
            guard let id = next["command_id"] as? String, !id.isEmpty,
                  let body = next["command"] as? [String: Any] else { return false }
            if receipts[id] != nil { nextIndex += 1; continue }
            guard let reply = SessionNote.ink(body) else { return false }
            return reply.kind == .reply
        }
        return false
    }

    static func nextInkCommandCoalesces(
        in commands: [InkCommand],
        after index: Int,
        receipts: [String: [String: Any]],
        allowed: Bool
    ) -> Bool {
        guard allowed else { return false }
        var nextIndex = index + 1
        while nextIndex < commands.count {
            let next = commands[nextIndex]
            if receipts[next.id] != nil { nextIndex += 1; continue }
            guard !next.isClear, let reply = next.note else { return false }
            return reply.kind == .reply
        }
        return false
    }

    // Only clear transient progress notes on computer.annotations.clear.
    // Never let an annotation clear command erase an active reply, done, or help notice.
    static func shouldClearNote(_ current: SessionNote?) -> Bool {
        guard let current else { return false }
        return !current.needsAlert
    }

    // Keep real replies (.reply, .help) from being overwritten by transient
    // progress labels or stale local screen-settle timeouts, and suppress routine
    // action confirmations (.done) from popping up on the Dynamic Island.
    static func shouldIgnoreDisplay(
        incoming: SessionNote?,
        current: SessionNote?,
        isLocal: Bool,
        sinceLastServerReply: Double
    ) -> Bool {
        if incoming?.kind == .done {
            return true
        }
        if incoming?.kind == .progress && current?.needsAlert == true {
            return true
        }
        if isLocal, incoming?.kind == .help, incoming?.isVoiceQuestion != true,
           current?.needsAlert == true, current?.kind != .help,
           sinceLastServerReply < 6 {
            return true
        }
        return false
    }
}

// Serialized off-main-actor persistence for saved replies. Coalesces back-to-back
// snapshots so only the latest history hits flash storage while preserving full
// replies, backup exclusion, and complete file protection.
final class ReplyStorage: @unchecked Sendable {
    private let queue = DispatchQueue(label: "skydive.replies.store", qos: .userInitiated)
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var directoryPrepared = false

    func load(from file: URL) throws -> [SavedReply] {
        try queue.sync {
            let data = try Data(contentsOf: file)
            return try JSONDecoder().decode([SavedReply].self, from: data)
        }
    }

    func saveAsync(
        _ items: [SavedReply],
        to file: URL,
        onResult: (@Sendable (Bool) -> Void)? = nil
    ) {
        let ticket: UInt64 = lock.withLock {
            generation &+= 1
            return generation
        }
        queue.async {
            let latest = self.lock.withLock { self.generation }
            guard ticket == latest else { return }
            do {
                try self.writeOnQueue(items, to: file)
                onResult?(true)
            } catch {
                self.directoryPrepared = false
                onResult?(false)
            }
        }
    }

    func clearSync(file: URL) throws {
        lock.withLock { generation &+= 1 }
        try queue.sync {
            directoryPrepared = false
            do {
                try FileManager.default.removeItem(at: file)
            } catch CocoaError.fileNoSuchFile { }
        }
    }

    func drain() {
        queue.sync {}
    }

    private func writeOnQueue(_ items: [SavedReply], to file: URL) throws {
        if !directoryPrepared {
            var directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            directoryPrepared = true
        }
        let data = try JSONEncoder().encode(items)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }
}

// Event-driven wakeup for post-action frame waits without fixed polling sleeps.
@MainActor final class SignalGate {
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    func signal() {
        guard !waiters.isEmpty else { return }
        let pending = waiters
        waiters.removeAll(keepingCapacity: true)
        for continuation in pending.values {
            continuation.resume()
        }
    }

    func wait(until deadline: ContinuousClock.Instant, while shouldWait: () -> Bool) async throws {
        while shouldWait() {
            try Task.checkCancellation()
            let now = ContinuousClock.now
            guard now < deadline else { return }
            let id = UUID()
            let remaining = now.duration(to: deadline)
            let timer = Task { [weak self] in
                try? await Task.sleep(for: remaining, clock: .continuous)
                self?.resume(id)
            }
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    if Task.isCancelled || !shouldWait() {
                        continuation.resume()
                    } else {
                        waiters[id] = continuation
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in self?.resume(id) }
            }
            timer.cancel()
        }
    }

    private func resume(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume()
    }
}

// A failed receipt is still a failure. Avoid turning an isolated missed
// observation into an alert, or duplicating it through the reply inbox.
struct ScreenRecovery {
    private var interruptedAt: Double?
    private var reported = false

    mutating func missed(at now: Double) -> Bool {
        defer { interruptedAt = now }
        guard let last = interruptedAt, now - last <= 20 else {
            reported = false
            return false
        }
        guard !reported else { return false }
        reported = true
        return true
    }

    func suppresses(_ note: SessionNote, at now: Double) -> Bool {
        guard note.kind == .help, let last = interruptedAt, now >= last, now - last <= 20 else { return false }
        let message = note.text.lowercased().replacingOccurrences(of:"’",with:"'")
        guard !message.contains("?"), !message.contains("unlock"), !message.contains("permission"),
              !message.contains("confirm") else { return false }
        return ["can't see the screen","can't see your screen","couldn't see an updated screen",
                "screen hasn't changed","screen didn't update","waiting for the screen",
                "couldn't control this screen"].contains { message.contains($0) }
    }
}
