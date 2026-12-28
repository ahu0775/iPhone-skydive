import Foundation

@main struct SessionOptionsTests {
    @MainActor static func main() throws {
        let name = "SkydiveTests." + UUID().uuidString
        let prefs = UserDefaults(suiteName:name)!
        defer { prefs.removePersistentDomain(forName:name) }
        precondition(SessionPrompt.load(from:prefs).mode == .controls)
        precondition(SessionPromptMode.allCases == [.empty,.iphone,.controls,.custom])
        precondition(SessionPrompt.load(from:prefs).effort == .automatic)
        for effort in SessionEffort.allCases {
            let selected = SessionPrompt(effort:effort)
            precondition(selected.save(to:prefs))
            let saved = SessionPrompt.load(from:prefs)
            precondition(saved.effort == effort)
            let payload = saved.session(width:720,height:1500,pairedLaunchAvailable:false)
            let spec = payload["computer"] as! [String:Any]
            precondition(spec["reasoning_effort"] as? String == (effort == .automatic ? nil : effort.rawValue))
        }
        prefs.set("unexpected",forKey:SessionEffort.key)
        precondition(SessionPrompt.load(from:prefs).effort == .automatic)
        print("135 service default and three explicit reasoning levels passed")
        let sample = "  一句自定义文字\n\"test\" {{width}} 🪂  "
        for mode in SessionPromptMode.allCases {
            let input = SessionPrompt(mode:mode,custom:sample)
            precondition(input.save(to:prefs))
            let saved = SessionPrompt.load(from:prefs)
            precondition(saved == input)
            for paired in [true,false] {
                let payload = saved.session(width:720,height:1500,pairedLaunchAvailable:paired)
                let data = try JSONSerialization.data(withJSONObject:payload)
                let result = try JSONSerialization.jsonObject(with:data) as! [String:Any]
                let spec = result["computer"] as! [String:Any]
                precondition(spec["platform"] as? String == "windows")
                precondition(result["type"] as? String == "skydive")
                let context = result["context"] as? String
                switch mode {
                case .empty:
                    precondition(result["context"] == nil)
                case .iphone:
                    precondition(context == "这是一部 iPhone。")
                case .controls:
                    let text = context!
                    precondition(text.contains("iPhone") && text.contains("720×1500"))
                    precondition(!text.contains("[[skydive:open:") && text.contains("文件夹"))
                    var quick = saved
                    quick.opening = .quick
                    precondition(quick.save(to:prefs))
                    precondition(SessionPrompt.load(from:prefs).opening == .quick)
                    let quickText = quick.context(width:720,height:1500,pairedLaunchAvailable:paired)!
                    precondition(quickText.contains("[[skydive:open:") == paired)
                    precondition(quickText.contains("文件夹") == !paired)
                    precondition(text.contains("computer.click") && text.contains("computer.text"))
                    for token in ["普通账号登录","[confirm]","付款或下单","不可恢复的删除","授予权限","账号安全变更",
                                  "听本人回答","取消","enter","backspace","整段输入","原生按键输入","自动整段粘贴","不要让本人手动粘贴","不要逐字点击屏幕键盘","核对内容","保持通话","本人明确口头要求","computer.hangup"] {
                        precondition(text.contains(token) && quickText.contains(token))
                        precondition(saved.template.contains(token))
                    }
                case .custom:
                    precondition(context == sample)
                }
                if mode != .custom { precondition(!String(decoding:data,as:UTF8.self).contains("一句自定义文字")) }
            }
        }
        let blank = SessionPrompt(mode:.custom,custom:" \t\n")
        precondition(!blank.save(to:prefs))
        precondition(SessionPrompt.load(from:prefs).custom == sample)
        precondition(SessionPrompt(mode:.empty).save(to:prefs))
        precondition(SessionPrompt.load(from:prefs).custom.isEmpty)
        prefs.set("unknown",forKey:SessionPrompt.modeKey)
        precondition(SessionPrompt.load(from:prefs).mode == .controls)

        precondition(SessionCheck.decode([:]).decision == .completed)
        precondition(SessionCheck.decode(["outcome":NSNull()]).kind == 2)
        precondition(SessionCheck.decode(["outcome":"not_a_verdict"]).decision == .unknown)
        precondition(SessionCheck.decode(["outcome":["allowed":true,"denied":true]]).decision == .blocked)
        precondition(SessionCheck.decode(["outcome":"ok","requires_user_confirmation":true]).decision == .owner)
        precondition(SessionCheck.decode(["status":"error"]).decision == .failed)
        precondition(SessionCheck.decode(["outcome":["verdict":"allowed"]]).decision == .allowed)
        precondition(SessionCheck.decode(["outcome":"allowed","decision":"denied"]).decision == .blocked)
        precondition(SessionCheck.decode(["outcome":["more":false]]).decision == .unknown)
        precondition(SessionCheck.decode(["outcome":42]).kind == 4)
        var review = ServiceReview()
        precondition(review.finish(.completed) == .completed && !review.awaitingOwner)
        precondition(review.finish(.owner) == .owner && review.awaitingOwner)
        precondition(review.finish(.completed) == .owner)
        precondition(review.finish(.unknown) == .unknown && review.awaitingOwner)
        precondition(review.finish(.failed) == .failed && review.awaitingOwner)
        precondition(review.finish(.blocked) == .blocked && review.blocked && !review.awaitingOwner)
        for next in [SessionCheck.completed,.owner,.unknown,.failed,.blocked] {
            precondition(review.finish(next) == .blocked && review.blocked)
        }
        precondition(review.finish(.allowed) == .allowed && !review.blocked)
        precondition(review.finish(.allowed) == .allowed && !review.awaitingOwner)
        precondition(ServiceReview.requestsOwner(["type":"computer.confirm"]))
        precondition(ServiceReview.requestsOwner(["type":"computer.request_confirmation"]))
        precondition(ServiceReview.requestsOwner(["type":"computer.click","requires_confirmation":true]))
        precondition(!ServiceReview.requestsOwner(["type":"computer.press","key":"enter"]))
        precondition(!ServiceReview.requestsOwner(["type":"computer.text","text":"确认"]))
        // A text command can outrun the first post-review frame by a few ms.
        // Only this fresh single-use reference can wait for the matching frame.
        let prior = UUID(), next = UUID()
        func window(_ decision: SessionCheck = .allowed, before: UUID? = nil,
                    start: Double = 10, reference: Int? = 7) -> ReviewedTyping<Int> {
            var w = ReviewedTyping<Int>()
            w.begin(reference:reference,scene:prior,at:start)
            w.finish(decision,before:before ?? prior,after:next,at:10.211)
            return w
        }
        for decision: SessionCheck in [.allowed,.completed,.unknown,.failed,.owner,.blocked] {
            var w = window(decision)
            let sample = w.take(plainText:true,scene:next,arrival:10.225,now:10.227)
            precondition(sample == (decision == .allowed ? 7 : nil))
            precondition(w.take(plainText:true,scene:next,arrival:10.250,now:10.260) == nil)
        }
        for var w in [window(before:UUID()),window(start:7),window(start:11),
                      window(reference:nil),ReviewedTyping<Int>()] {
            precondition(w.take(plainText:true,scene:next,arrival:10.225,now:10.3) == nil)
        }
        for (plain,scene,arrival,now) in [(false,next,10.225,10.3),(true,prior,10.225,10.3),
                                           (true,next,10.210,10.3),(true,next,11.1,11.2),
                                           (true,next,10.225,12.0)] {
            var w = window()
            precondition(w.take(plainText:plain,scene:scene,arrival:arrival,now:now) == nil)
            precondition(w.take(plainText:true,scene:next,arrival:10.30,now:10.31) == nil)
        }
        var duplicateCheck = window()
        duplicateCheck.finish(.allowed,before:next,after:next,at:10.222)
        precondition(duplicateCheck.take(plainText:true,scene:next,arrival:10.225,now:10.227) == nil)
        print("Reviewed typing: single pass at +14ms, expired, switched, refused and duplicate checks passed")
        print("135 default, custom prompts, explicit owner review, service rejection and fresh allow passed")
        var typed = TypedInstruction()
        typed.set("  打开计算器  ")
        let packet = typed.take()
        precondition(packet?["text"] == "打开计算器" && packet?["type"] == "input.text.append")
        precondition(packet?["source"] == "typed" && typed.take() == nil)
        typed.set("   ")
        precondition(!typed.prepared)
        typed.set(String(repeating:"字",count:1601))
        precondition(!typed.prepared)
        typed.set("未发送")
        typed.discard()
        precondition(!typed.prepared)
        let launch = SkydiveLaunch()
        launch.sessionChanged(true)
        precondition(!launch.reserve(now:1))
        launch.sessionChanged(false)
        launch.preparationChanged(true)
        precondition(!launch.reserve(now:2))
        launch.preparationChanged(false)
        precondition(launch.reserve(now:3))
        precondition(!launch.reserve(now:3.1))
        launch.finishPresentation() // user cancelled the transition
        precondition(!launch.consume(now:4))
        precondition(launch.reserve(now:5))
        launch.sessionChanged(true) // another entry point won the race
        launch.sessionChanged(false)
        precondition(!launch.request(now:6))
        launch.finishPresentation()
        precondition(launch.reserve(now:7))
        precondition(launch.request(now:8))
        launch.finishPresentation()
        precondition(!launch.reserve(now:8.1))
        precondition(launch.consume(now:9))
        precondition(!launch.consume(now:9.1))
        precondition(launch.reserve(now:10))
        precondition(launch.request(now:11))
        launch.finishPresentation()
        precondition(!launch.consume(now:22))
        precondition(launch.reserve(now:23))
        precondition(launch.request(now:24))
        launch.finishPresentation()
        launch.preparationChanged(true)
        precondition(launch.pending == nil)
        print("All four prompt modes, persistence and shortcut handoff passed")
    }
}
