// Modified by f1owerain for iPhone-skydive. See CHANGELOG.md.
import Foundation

// Plain text only. Only the bounded preview goes into a Live Activity.
// Never pass these strings to input delivery or the diagnostic recorder.
struct SessionNote: Codable, Hashable, Sendable {
    enum Kind: String, Codable { case progress, reply, help, done }
    let kind: Kind
    let text: String

    init?(_ kind: Kind, _ raw: String?) {
        guard let raw else { return nil }
        let clean = String(raw.unicodeScalars.filter {
            // Foundation includes the Unicode join controls in controlCharacters.
            // Preserve joined emoji and scripts across character-based pages.
            $0.value == 0x200D || $0.value == 0x200C ||
                !CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0)
        }).trimmingCharacters(in:.whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        self.kind = kind
        text = kind == .progress ? Self.clip(clean,bytes:240) : clean
    }

    private static func clip(_ value:String,bytes:Int) -> String {
        guard value.utf8.count > bytes else { return value }
        var result = ""
        for character in value {
            if result.utf8.count + character.utf8.count > bytes - 3 { break }
            result.append(character)
        }
        return result + "…"
    }

    // Processing text changes several times during a command. Keep it in-app
    // so the system does not animate the compact activity for every step.
    var showsInLiveActivity: Bool { kind != .progress }

    var needsAlert: Bool {
        kind == .reply || kind == .help
    }

    // A question uses the current call's existing microphone and notification
    // channel. No transcript, synthesized answer or approval token is created.
    private static let questionTitle = "请确认 · "
    var isVoiceQuestion: Bool { kind == .help && text.hasPrefix(Self.questionTitle) }

    static func voiceQuestion(_ subject: String) -> SessionNote? {
        let summary = subject.split(whereSeparator: { $0.isWhitespace }).joined(separator:" ")
        guard !summary.isEmpty else { return nil }
        // Don't silently truncate an amount or recipient before asking.
        let detail = summary.utf8.count <= 168 ? summary : "请先说「取消」，让助手简短说明操作和对象"
        return SessionNote(.help, questionTitle + detail +
            (summary.utf8.count <= 168 ? "\n请说「确认」或「取消」。" : "。"))
    }

    /// A voice request and a click in the same packet cannot be a reply to
    /// one another. Handle the question but do not execute that packet's input.
    static func asksInBatch(_ commands: [[String:Any]]) -> Bool {
        commands.contains { entry in
            guard let body = entry["command"] as? [String:Any] else { return false }
            return ink(body)?.isVoiceQuestion == true
        }
    }

    var preview: SessionNote {
        let compact = text.split(whereSeparator: { $0.isWhitespace }).joined(separator:" ")
        return SessionNote(kind,Self.clip(compact,bytes:240)) ?? self
    }

    func appending(_ fragment: SessionNote) -> SessionNote {
        guard fragment.text != text else { return self }
        return SessionNote(kind,text + "\n" + fragment.text) ?? self
    }

    static func ink(_ body: [String:Any]) -> SessionNote? {
        let text: String?
        switch body["type"] as? String {
        case "computer.label":
            text = body["text"] as? String
        case "computer.ink":
            let ink = body["ink"] as? [String:Any] ?? body
            guard let tool = (ink["tool"] ?? body["tool"]) as? String,
                  ["text1","text"].contains(tool.lowercased()) else { return nil }
            text = (ink["text"] ?? body["text"]) as? String
        default: return nil
        }
        guard let reply = SessionNote(.reply,text) else { return nil }
        if reply.text.lowercased().hasPrefix("[confirm]") {
            return voiceQuestion(String(reply.text.dropFirst("[confirm]".count)))
        }
        for (prefix,kind) in [("[done]",Kind.done),("[help]",.help)] where reply.text.lowercased().hasPrefix(prefix) {
            return SessionNote(kind,String(reply.text.dropFirst(prefix.count)))
        }
        return reply
    }

    static func label(_ event: [String:Any]) -> SessionNote? {
        guard event["type"] as? String == "computer.label.updated" else { return nil }
        return SessionNote(.progress,event["title"] as? String)
    }
}

struct SavedReply: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let date: Date
    let note: SessionNote

    static func insert(_ entry: SavedReply, into items: inout [SavedReply]) -> [UUID] {
        items.removeAll { $0.id == entry.id }
        items.insert(entry,at:0)
        let expired = items.dropFirst(30).map(\.id)
        items.removeLast(expired.count)
        return expired
    }
}

// Keep transient connection status separate from answers and saved history.
enum ControlIssue: String, Codable, Sendable {
    case screen, touch, orientation, safety, silent, muted, interrupted, disconnected, service, confirmation

    var title: String {
        switch self {
        case .screen: "正在等待屏幕画面"
        case .touch: "正在等待触控"
        case .orientation: "请旋转 iPhone"
        case .safety: "正在检查此操作"
        case .silent: "未检测到声音"
        case .muted: "已暂停 · 麦克风静音"
        case .interrupted: "已暂停 · 音频中断"
        case .disconnected: "手机已断开"
        case .service: "连接中断"
        case .confirmation: "需要确认"
        }
    }

    var hint: String {
        switch self {
        case .screen: "请解锁 iPhone 并保持屏幕常亮。"
        case .touch: "如果控制未恢复，请在 Skydive 中重新连接。"
        case .orientation: "请竖直握持 iPhone 以继续。"
        case .safety: "请等待检查完成。"
        case .silent: "请检查麦克风和音频输入。"
        case .muted: "打开 Skydive，取消静音并继续。"
        case .interrupted: "音频恢复后，请在 Skydive 中继续。"
        case .disconnected: "打开 Skydive 重新连接这台 iPhone。"
        case .service: "请检查网络并开始新会话。"
        case .confirmation: "请核对请求后用语音回应。服务需要单独验证时，请按提示完成。"
        }
    }
}

struct ControlWait {
    private var candidate: ControlIssue?
    private var since = 0.0
    mutating func update(_ reason: ControlIssue?, now: Double) -> ControlIssue? {
        if reason != candidate {
            candidate = reason
            since = now
        }
        // Let the bounded capture recovery finish before requesting assistance.
        let threshold = reason == .screen || reason == .touch ? 5.2 : 1.5
        return now - since >= threshold ? reason : nil
    }
}
