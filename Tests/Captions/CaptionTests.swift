// Modified by f1owerain for iPhone-skydive. See CHANGELOG.md.
import Foundation

@main struct CaptionTests {
    static func main() {
        let raw = Data(#"{"type":"computer.commands","updates":[{"op":"begin","command_id":"a","command_type":"computer.label","preview":{"text":"请"}},{"op":"delta","field":"text","command_id":"a","append":"看屏幕"},{"op":"delta","field":"other","command_id":"a","append":"不要显示"}]}"#.utf8)
        guard case .preview(let parts) = ReplyPipeline.extractFastFeedback(from:raw) else { fatalError("preview") }
        precondition(parts == [.begin("a","请"),.append("a","看屏幕")])
        var timeline = CaptionTimeline()
        timeline.preview(parts, at:0)
        let idle = timeline.slide(at:0)
        timeline.begin(at:1)
        timeline.preview(parts, at:0)
        precondition(timeline.slide(at:1) == idle)
        timeline.preview(parts, at:2)
        precondition(timeline.slide(at:3).body == "请看屏幕")
        let ready = Data(#"{"type":"computer.commands","updates":[{"op":"ready","command_id":"a","command":{"type":"computer.label","text":"现在可以了"}}]}"#.utf8)
        guard case .inkBatch(let commands) = ReplyPipeline.extractFastFeedback(from:ready),
              commands.count == 1, let note = commands.first?.note else { fatalError("label") }
        timeline.close("a",at:3)
        timeline.show(note,at:3)
        timeline.preview(parts, at:4)
        timeline.show(SessionNote(.progress,"正在打开")!,at:5)
        precondition(timeline.slide(at:6).body == "现在可以了")
        precondition(timeline.slide(at:6).heading == "正在打开")
        precondition(timeline.slide(at:60).heading == "ChatGPT 回复")
        timeline.preview([.begin("b","草稿")],at:61)
        timeline.preview([.cancel("b")],at:62)
        precondition(timeline.slide(at:62).body == "现在可以了")
        timeline.preview([.begin("c","待清除")],at:63)
        timeline.close("clear",at:64,clear:true)
        precondition(timeline.slide(at:64).body == "现在可以了")
        timeline.preview([.begin("d","超时")],at:65)
        precondition(timeline.slide(at:76).body == "现在可以了")
        timeline.begin(at:77, checking:true)
        timeline.show(note,at:78)
        precondition(timeline.slide(at:78).heading == "操作已暂停")
        timeline.begin(at:79)
        timeline.show(note,at:78)
        precondition(timeline.slide(at:80) == idle)
        let answer = String(repeating:"中", count:36) + "👩🏽‍💻"
        timeline.show(SessionNote(.reply,answer)!,at:81)
        precondition(timeline.slide(at:82).page == "1/2")
        precondition(timeline.slide(at:86).body == "👩🏽‍💻")
        precondition(!timeline.needsTick(at:86))
        timeline.show(SessionNote(.reply,"迟到的旧答复")!,at:80)
        precondition(timeline.slide(at:87).page == "2/2")
        let text = ["type":"computer.text","text":"private"]
        precondition(SessionNote.ink(text) == nil)
        precondition(SessionNote.ink(["type":"computer.label","text":" [help] 等待确认 "])?.kind == .help)
        precondition(SessionNote.ink(["type":"computer.ink","text":"已有输入","tool":"text1"])?.text == "已有输入")
        precondition(CaptionFragment.decode(["op":"begin","command_type":"computer.text","command_id":"f"]) == nil)
        let mixed = Data(#"{"type":"computer.commands","updates":[{"op":"ready","command_id":"1","command":{"type":"computer.click"}},{"op":"ready","command_id":"2","command":{"type":"computer.label","text":"答复"}}]}"#.utf8)
        precondition(ReplyPipeline.extractFastFeedback(from:mixed) == nil)
        print("131 captions: labels, progress, drafts, late/duplicate events, clear, safety, paging, legacy ink and mixed actions passed")
    }
}
