// Modified by f1owerain for iPhone-skydive. See CHANGELOG.md.
import Foundation

/// Monotonic, single-use handoff from the inline call view to AVKit.
/// No new attempt after a close, a failed callback or a timeout.
struct CaptionStartup: Equatable {
    enum Phase { case idle, waiting, armed, starting, running, failed }
    enum Problem: Int {
        case sourceMissing = 10, inactive, unavailable, rejected, timedOut
        var title: String {
            switch self {
            case .sourceMissing: "字幕区还未显示。请回到首页再点一次。"
            case .inactive: "Skydive 尚未回到前台，未能准备小窗。"
            case .unavailable: "系统暂未提供可用的小窗。可以先关闭其他应用的画中画再试。"
            case .rejected: "系统拒绝了本次小窗请求。"
            case .timedOut: "小窗启动超时，未收到系统完成通知。"
            }
        }
    }
    enum Step: Equatable { case wait, prepare, arm, start, fail(Problem) }
    private(set) var phase: Phase = .idle
    private(set) var problem: Problem?
    private(set) var automatic = false
    private var deadline = 0.0
    private var readyAt: Double?
    var pending: Bool { phase == .waiting || phase == .armed || phase == .starting }
    var holdsNavigation: Bool { phase == .waiting || (phase == .starting && !automatic) }

    mutating func request(at now: Double, automatic: Bool) {
        guard phase == .idle || phase == .failed else { return }
        self = Self()
        self.automatic = automatic
        deadline = now + 3
        phase = .waiting
    }

    mutating func poll(at now: Double, active: Bool, visible: Bool, prepared: Bool, possible: Bool) -> Step {
        guard pending else { return .wait }
        if now >= deadline {
            if phase == .starting { return .fail(.timedOut) }
            if phase == .armed { return .fail(.unavailable) }
            if !active { return .fail(.inactive) }
            return .fail(visible && prepared ? .unavailable : .sourceMissing)
        }
        guard phase == .waiting, active, visible else { return .wait }
        guard prepared else { return .prepare }
        if automatic {
            // Inline eligibility is evaluated again by AVKit on backgrounding.
            // Don't let a false foreground "possible" strand the call at home.
            if readyAt == nil { readyAt = now }
            guard now - (readyAt ?? now) >= (possible ? 0.2 : 0.8) else { return .wait }
            phase = .armed
            deadline = now + 8
            return .arm
        }
        guard possible else { return .wait }
        willStart(at:now)
        return .start
    }

    mutating func willStart(at now: Double) {
        guard phase == .waiting || phase == .armed else { return }
        phase = .starting
        deadline = now + 5
    }

    mutating func didStart() {
        if pending { phase = .running }
    }

    mutating func fail(_ problem: Problem) {
        guard pending else { return }
        self.problem = problem
        phase = .failed
    }
}

/// In-memory view of one call. No microphone transcription or screen pixels.
struct CaptionTimeline {
    struct Slide: Equatable {
        var heading: String
        var body: String
        var page = ""
    }
    private struct Draft {
        let id: String
        var text: String
        var timestamp: Double
    }
    private var drafts: [Draft] = []
    private var answer: SessionNote?
    private var progress: String?
    private var since = Double.infinity
    private var finalAt = -Double.infinity
    private var progressAt = -Double.infinity
    private var answerAt = -Double.infinity
    private var pages: [String] = []
    private var completed: [String] = []
    private(set) var checking = false

    mutating func begin(at now: Double, checking: Bool = false) {
        self = Self()
        self.checking = checking
        since = checking ? .infinity : now
    }

    mutating func preview(_ items: [CaptionFragment], at arrival: Double) {
        guard arrival >= since, arrival >= finalAt else { return }
        for item in items {
            switch item {
            case let .begin(id, text):
                guard !completed.contains(id), !drafts.contains(where: { $0.id == id }) else { continue }
                if drafts.count == 16 { drafts.removeFirst() }
                drafts.append(Draft(id:id, text:String(text.prefix(4096)), timestamp:arrival))
            case let .append(id, text):
                guard let i = drafts.firstIndex(where: { $0.id == id }), arrival >= drafts[i].timestamp else { continue }
                let remaining = 4096 - drafts[i].text.count
                drafts[i].text += text.prefix(remaining)
                drafts[i].timestamp = arrival
            case let .cancel(id):
                close(id, at:arrival)
            }
        }
    }

    mutating func close(_ id: String, at arrival: Double, clear: Bool = false) {
        guard arrival >= since else { return }
        drafts.removeAll { $0.id == id }
        if id.utf8.count <= 256 {
            completed.append(id)
            if completed.count > 64 { completed.removeFirst() }
        }
        if clear, arrival >= finalAt {
            drafts.removeAll()
            finalAt = arrival
            progress = nil
            progressAt = arrival
        }
    }

    mutating func show(_ note: SessionNote, at arrival: Double) {
        guard arrival >= since else { return }
        if note.kind == .progress || note.kind == .done {
            guard arrival >= progressAt, arrival >= finalAt else { return }
            progress = note.kind == .done ? "已完成" : String(note.preview.text.prefix(20))
            progressAt = arrival
            return
        }
        guard arrival >= finalAt else { return }
        finalAt = arrival
        if arrival >= progressAt { progress = nil }
        answer = note.preview
        answerAt = arrival
        pages.removeAll()
        var rest = note.preview.text[...]
        while !rest.isEmpty {
            let part = rest.prefix(36)
            pages.append(String(part))
            rest = rest.dropFirst(part.count)
        }
    }

    func needsTick(at now: Double) -> Bool {
        now - progressAt < 12 || drafts.contains { now - $0.timestamp < 10 } ||
            (pages.count > 1 && now - answerAt < Double(pages.count - 1) * 4)
    }

    func slide(at now: Double) -> Slide {
        if checking { return Slide(heading:"操作已暂停", body:"正在等待安全检查") }
        if let draft = drafts.last(where: { now - $0.timestamp < 10 && !$0.text.isEmpty }),
           let note = SessionNote(.reply,draft.text) {
            return Slide(heading:"正在回复", body:String(note.text.suffix(36)))
        }
        let status = now - progressAt < 12 ? progress : nil
        if let answer, !pages.isEmpty {
            let index = min(pages.count - 1, Int(max(0, now - answerAt) / 4))
            return Slide(heading: answer.isVoiceQuestion ? "等待语音确认" : answer.kind == .help ? "需要你协助" : status ?? "ChatGPT 回复",
                         body:pages[index], page:pages.count > 1 ? "\(index + 1)/\(pages.count)" : "")
        }
        return Slide(heading: status == nil ? "实时会话" : "操作进度",
                     body:status ?? "等待 ChatGPT 回复…")
    }
}
