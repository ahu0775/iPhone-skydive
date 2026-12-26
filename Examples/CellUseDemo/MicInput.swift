// Modified by f1owerain for iPhone-skydive. See CHANGELOG.md.
import Foundation

enum MicInput {
    static let key = "skydive.inputGainPercent.v1"
    static func normalized(_ value: Int) -> Int {
        (50...300).contains(value) ? value : 100
    }
    static func load(from defaults: UserDefaults = .standard) -> Int {
        normalized(defaults.integer(forKey:key))
    }
    @discardableResult
    static func save(_ value: Int, to defaults: UserDefaults = .standard) -> Int {
        let percent = normalized(value)
        defaults.set(percent, forKey:key)
        return percent
    }
}

#if os(iOS)
import SwiftUI

@MainActor
struct MicGainControl: View {
    let live: GlideLive
    @State private var expanded = false
    @State private var level = 0
    @Environment(\.scenePhase) private var phase

    var body: some View {
        DisclosureGroup(isExpanded:$expanded) {
            VStack(alignment:.leading, spacing:10) {
                Slider(value:Binding(get:{ Double(live.micPercent) },
                                     set:{ live.setMicPercent(Int($0.rounded())) }),
                       in:50...300, step:10)
                    .accessibilityLabel("麦克风输入音量")
                    .accessibilityValue("\(live.micPercent)%")
                HStack {
                    Text("50%")
                    Spacer()
                    Button("恢复原声") { live.setMicPercent(100) }
                        .buttonStyle(.borderless).disabled(live.micPercent == 100)
                        .frame(minHeight:44)
                    Spacer()
                    Text("300%")
                }
                if live.streaming {
                    if live.micMuted {
                        Label("已静音，调节音量不会取消静音", systemImage:"mic.slash")
                    } else {
                        ProgressView(value:Double(level), total:8) { Text("当前输入电平") }
                    }
                }
                Text("100% 保持原声。声音小时先试 150%。放大也会增加环境声，响声会自动限幅。只影响本机发出的语音。")
                    .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            .font(.footnote)
            .padding(.vertical,6)
        } label: {
            HStack {
                Label("麦克风输入音量",systemImage:"mic")
                Spacer()
                Text("\(live.micPercent)%").monospacedDigit().foregroundStyle(.secondary)
            }
            .frame(minHeight:44)
        }
        .task(id:expanded && phase == .active && live.streaming && !live.micMuted) {
            level = 0
            guard expanded, phase == .active, live.streaming, !live.micMuted else { return }
            var meter = VoiceMeter()
            while !Task.isCancelled {
                level = min(8, meter.sample(live.micMeter).max() ?? 0)
                do { try await Task.sleep(for:.milliseconds(100)) } catch { return }
            }
        }
    }
}
#endif
