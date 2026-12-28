// Disposable simulator only. This tests UIKit paste and focus, not remote HID.
// No access to a user's phone, credentials, app data, screens or clipboard.
import UIKit

@MainActor enum SimulatorTyping {
    static func run() async -> String {
        var front: UIWindow?
        for _ in 0..<100 {
            if let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where:{ $0.activationState == .foregroundActive })?.keyWindow {
                front = window
                break
            }
            try? await Task.sleep(for:.milliseconds(50))
        }
        guard let window = front else { return "no-window" }
        let field = UITextField(frame:CGRect(x:20,y:164,width:window.bounds.width-40,height:54))
        field.borderStyle = .roundedRect
        field.backgroundColor = .white
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        window.addSubview(field)
        defer {
            field.resignFirstResponder()
            field.removeFromSuperview()
        }
        guard field.becomeFirstResponder() else { return "no-focus" }
        try? await Task.sleep(for:.milliseconds(650))
        // UIKit-only: the native command map and transport completions are
        // tested separately. This does not claim to inject hardware events.
        let address = "https://example.test/Ab?x=123&y=A#top"
        for letter in address { field.insertText(String(letter)) }
        guard field.text == address && field.isFirstResponder else { return "address" }
        field.text = ""
        let expected = "测试 007 Café 🪂"
        let pasteboard = UIPasteboard.general
        pasteboard.setItems([["public.utf8-plain-text":expected]],options:[.localOnly:true])
        field.paste(nil)
        for _ in 0..<100 where field.text != expected {
            try? await Task.sleep(for:.milliseconds(50))
        }
        guard field.text == expected else { return "paste" }
        guard field.isFirstResponder else { return "focus-after-paste" }
        field.insertText("!")
        guard field.text == expected + "!" else { return "edit" }
        guard field.resignFirstResponder(), field.becomeFirstResponder() else { return "refocus" }
        let line = TypingObservation.Line(text:field.text ?? "",y:0.25)
        guard TypingObservation.matches(expected,before:[],after:[line],target:0.25),
              !TypingObservation.matches(expected,before:[line],after:[line],target:0.25)
        else { return "receipt" }
        return "passed"
    }
}
