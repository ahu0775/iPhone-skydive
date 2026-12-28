// Modified by f1owerain for iPhone-skydive. See CHANGELOG.md.
import Foundation

@main struct CaptionTests {
    static func main() {
        testStartup()
        testQuestion()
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
        print("132 captions: labels, progress, drafts, late/duplicate events, clear, safety, paging, legacy ink and mixed actions passed")
    }
    static func testStartup() {
        var auto = CaptionStartup()
        auto.request(at:1,automatic:true)
        precondition(auto.holdsNavigation)
        precondition(auto.poll(at:1,active:false,visible:false,prepared:false,possible:false) == .wait)
        precondition(auto.poll(at:1.1,active:true,visible:true,prepared:false,possible:false) == .prepare)
        precondition(auto.poll(at:1.2,active:true,visible:true,prepared:true,possible:false) == .wait)
        precondition(auto.poll(at:2.2,active:true,visible:true,prepared:true,possible:false) == .arm)
        precondition(!auto.holdsNavigation && auto.phase == .armed)
        precondition(auto.poll(at:2.3,active:false,visible:false,prepared:true,possible:true) == .wait)
        auto.willStart(at:2.4)
        auto.didStart()
        auto.request(at:3,automatic:false)
        auto.fail(.rejected)
        precondition(auto.phase == .running && !auto.pending)
        auto = CaptionStartup()
        auto.didStart()
        precondition(auto.phase == .idle && !auto.holdsNavigation)
        var manual = CaptionStartup()
        manual.request(at:1,automatic:false)
        precondition(manual.poll(at:1,active:true,visible:true,prepared:true,possible:false) == .wait)
        precondition(manual.poll(at:1.1,active:true,visible:true,prepared:true,possible:true) == .start)
        precondition(manual.poll(at:1.2,active:true,visible:true,prepared:true,possible:true) == .wait)
        precondition(manual.poll(at:7,active:true,visible:true,prepared:true,possible:true) == .fail(.timedOut))
        manual.fail(.timedOut)
        manual.didStart()
        precondition(manual.phase == .failed && !manual.holdsNavigation && manual.problem == .timedOut)
        manual.request(at:8,automatic:false)
        manual.fail(.rejected)
        precondition(manual.problem == .rejected)
        for (visible, active, error) in [(false,true,CaptionStartup.Problem.sourceMissing),
                                        (false,false,.inactive),(true,true,.unavailable)] {
            manual.request(at:10,automatic:false)
            precondition(manual.poll(at:14,active:active,visible:visible,prepared:visible,possible:false) == .fail(error))
            manual.fail(error)
            precondition(!manual.pending && !manual.holdsNavigation)
        }
        auto.request(at:0,automatic:true)
        _ = auto.poll(at:0.2,active:true,visible:true,prepared:true,possible:true)
        precondition(auto.poll(at:0.5,active:true,visible:true,prepared:true,possible:true) == .arm)
        precondition(auto.poll(at:9,active:false,visible:false,prepared:true,possible:false) == .fail(.unavailable))
        print("132 caption startup, manual/automatic, delayed readiness, close, rejection and timeout passed")
    }

    static func testQuestion() {
        let label = ["type":"computer.label","text":"[confirm] 下单购买一件商品，共 8 元"]
        let prompt = SessionNote.ink(label)!
        precondition(prompt.isVoiceQuestion && prompt.needsAlert && prompt.showsInLiveActivity)
        precondition(prompt.text.contains("8 元") && prompt.text.contains("取消"))
        precondition(SessionNote.ink(["type":"computer.text","text":"[confirm] 示例"]) == nil)
        precondition(SessionNote.ink(["type":"computer.label","text":"[confirm] "]) == nil)
        precondition(!SessionNote.ink(["type":"computer.label","text":"普通登录"])!.isVoiceQuestion)
        precondition(SessionNote.voiceQuestion(String(repeating:"示",count:100))!.text.contains("简短"))
        precondition(ReminderRoute.choose(prompt,mode:.banner,backgrounded:true,canShowBanner:true,tryIsland:{ fatalError() }) == .banner)
        precondition(!ReplyPipeline.shouldClearNote(prompt))
        let click = ["command":["type":"computer.click"]]
        precondition(SessionNote.asksInBatch([click,["command":label]]))
        precondition(SessionNote.asksInBatch([["command":label],click]))
        precondition(!SessionNote.asksInBatch([click]))
        let data = Data(#"{"type":"computer.commands","updates":[{"op":"ready","command_id":"a","command":{"type":"computer.label","text":"[confirm] 永久删除草稿"}}]}"#.utf8)
        guard case .inkBatch(let commands) = ReplyPipeline.extractFastFeedback(from:data),
              commands.first?.note?.isVoiceQuestion == true else { fatalError("missing voice question") }
        var timeline = CaptionTimeline()
        timeline.begin(at:0)
        timeline.show(prompt,at:1)
        precondition(timeline.slide(at:1).heading == "等待语音确认")
        precondition(timeline.slide(at:1).body.contains("8 元"))
        print("132 question preview, alert, mixed batch isolation and fast path passed")
    }
}
