// Modified by f1owerain for iPhone-skydive. See CHANGELOG.md.
import SwiftUI
import Combine
import AVKit

/// An alternate view of the active WebRTC screen call. The call owns the
/// audio session. This object never starts playback, capture or phone input.
@MainActor final class CallCaptions: NSObject, ObservableObject, @preconcurrency AVPictureInPictureControllerDelegate {
    enum Event: Int { case preparing = 1, attached, armed, startRequested, willStart, started, stopped }
    var onEvent: ((Int,Int) -> Void)?
    @Published var requested = false
    @Published private var launch = CaptionStartup()
    var phase: CaptionStartup.Phase { launch.phase }
    var holdsNavigation: Bool { launch.holdsNavigation }
    var problem: CaptionStartup.Problem? { launch.problem }
    @Published private(set) var slide = CaptionTimeline.Slide(heading:"实时会话", body:"等待 ChatGPT 回复…")
    @Published private(set) var muted = false
    @Published private(set) var actions = 0
    let supported = AVPictureInPictureController.isPictureInPictureSupported()
    weak var anchor: UIView?
    private var pip: AVPictureInPictureController?
    private var call: AVPictureInPictureVideoCallViewController?
    private var content: UIHostingController<CaptionCard>?
    private var startup: Task<Void,Never>?
    private var refresh: Task<Void,Never>?
    private var timeline = CaptionTimeline()
    private var live = false
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func begin(at startedAt: Double, checking: Bool, muted: Bool, actions: Int, handoff: Bool = false) {
        live = true
        self.muted = muted
        self.actions = actions
        timeline.begin(at:startedAt, checking:checking)
        render()
        // Consume the opt-in exactly once, never on a later return to the app.
        let shouldStart = requested
        requested = false
        if shouldStart && !checking { start(automatic:handoff) }
    }

    func check(_ checking: Bool) {
        guard live else { return }
        timeline.begin(at:now, checking:checking)
        render()
    }

    func status(muted: Bool, actions: Int) {
        guard live else { return }
        self.muted = muted
        self.actions = actions
        render()
    }

    func preview(_ fragments: [CaptionFragment], at arrival: Double) {
        guard live else { return }
        timeline.preview(fragments, at:arrival)
        schedule()
    }

    func close(_ id: String, at arrival: Double, clear: Bool) {
        guard live else { return }
        timeline.close(id, at:arrival, clear:clear)
        if clear { render() }
        else { schedule() }
    }

    func show(_ note: SessionNote, at arrival: Double) {
        guard live else { return }
        timeline.show(note, at:arrival)
        render()
    }

    // Draw at most ten draft updates per second. Keep a slow tick only
    // while a page, draft expiry or transient progress update is pending.
    private func schedule() {
        guard live, refresh == nil else { return }
        refresh = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(100)) } catch { return }
            self?.refresh = nil
            self?.render()
        }
    }

    private func render() {
        let next = timeline.slide(at:now)
        if slide != next { slide = next }
        let card = CaptionCard(slide:slide, muted:muted, actions:actions)
        if content?.rootView != card { content?.rootView = card }
        if timeline.needsTick(at:now) { schedule() }
    }

    var sourceIsVisible: Bool {
        guard let anchor, let window = anchor.window, window.windowScene?.activationState == .foregroundActive,
              !anchor.bounds.isEmpty, !window.isHidden else { return false }
        var ancestor: UIView? = anchor
        while let view = ancestor {
            if view.isHidden || view.alpha < 0.01 { return false }
            ancestor = view.superview
        }
        return window.bounds.intersects(anchor.convert(anchor.bounds,to:window))
    }

    func start(automatic: Bool = false) {
        guard live, !timeline.checking, supported, pip == nil, !launch.pending else { return }
        launch.request(at:now, automatic:automatic)
        onEvent?(Event.preparing.rawValue,automatic ? 1 : 0)
        startup = Task { [weak self] in
            while !Task.isCancelled, let self, self.live, self.launch.pending {
                self.advance()
                do { try await Task.sleep(for:.milliseconds(100)) } catch { return }
            }
        }
    }

    private func advance() {
        if let pip, pip.isPictureInPictureActive {
            pictureInPictureControllerDidStartPictureInPicture(pip)
            return
        }
        let possible = pip?.isPictureInPicturePossible == true
        var next = launch
        let step = next.poll(at:now, active:UIApplication.shared.applicationState == .active,
                             visible:sourceIsVisible, prepared:pip != nil, possible:possible)
        if next != launch { launch = next }
        switch step {
        case .wait: break
        case .prepare:
            if let anchor { prepare(source:anchor) }
        case .arm:
            onEvent?(Event.armed.rawValue,possible ? 1 : 0)
        case .start:
            onEvent?(Event.startRequested.rawValue,1)
            pip?.startPictureInPicture()
        case .fail(let reason): fail(reason)
        }
    }

    private func prepare(source: UIView) {
        let call = AVPictureInPictureVideoCallViewController()
        call.preferredContentSize = CGSize(width:360, height:158)
        let host = UIHostingController(rootView:CaptionCard(slide:slide, muted:muted, actions:actions))
        call.addChild(host)
        host.view.frame = call.view.bounds
        host.view.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        host.view.backgroundColor = .black
        call.view.addSubview(host.view)
        host.didMove(toParent:call)
        let source = AVPictureInPictureController.ContentSource(
            activeVideoCallSourceView:source, contentViewController:call)
        let controller = AVPictureInPictureController(contentSource:source)
        controller.canStartPictureInPictureAutomaticallyFromInline = launch.automatic
        controller.delegate = self
        self.call = call
        content = host
        pip = controller
        onEvent?(Event.attached.rawValue,controller.isPictureInPicturePossible ? 1 : 0)
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        guard controller === pip, live, launch.pending else { return }
        launch.willStart(at:now)
        onEvent?(Event.willStart.rawValue,1)
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        guard controller === pip, live else { controller.stopPictureInPicture(); return }
        guard launch.pending else { return }
        startup?.cancel()
        startup = nil
        launch.didStart()
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        onEvent?(Event.started.rawValue,1)
        render()
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        if controller === pip { fail(.rejected,code:(error as NSError).code) }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        if controller === pip { dismiss(stop:false) }
    }

    private func fail(_ reason: CaptionStartup.Problem, code: Int = 0) {
        guard launch.pending else { return }
        launch.fail(reason)
        onEvent?(reason.rawValue,code)
        releaseWindow(stop:true)
    }

    func dismiss(stop: Bool = true) {
        if pip != nil || launch.pending { onEvent?(Event.stopped.rawValue,0) }
        launch = CaptionStartup()
        releaseWindow(stop:stop)
    }

    private func releaseWindow(stop: Bool) {
        startup?.cancel()
        startup = nil
        let controller = pip
        controller?.delegate = nil
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        content?.view.isHidden = true
        if stop { controller?.stopPictureInPicture() }
        controller?.contentSource = nil
        pip = nil
        call = nil
        content = nil
    }

    func end() {
        live = false
        requested = false
        dismiss()
        refresh?.cancel()
        refresh = nil
        actions = 0
        muted = false
        timeline = CaptionTimeline()
        render()
        onEvent = nil
    }
}

private struct CaptionCard: View, Equatable {
    let slide: CaptionTimeline.Slide
    let muted: Bool
    let actions: Int

    var body: some View {
        GeometryReader { geo in
            let unit = min(geo.size.width / 360, geo.size.height / 158)
            VStack(alignment:.leading, spacing:8 * unit) {
                HStack(spacing:6 * unit) {
                    Circle().fill(.mint).frame(width:8 * unit,height:8 * unit)
                    Text(slide.heading).lineLimit(1).minimumScaleFactor(0.7)
                    Spacer(minLength:2)
                    if !slide.page.isEmpty { Text(slide.page).monospacedDigit() }
                    Image(systemName:muted ? "mic.slash.fill" : "mic.fill")
                    Text("\(actions) 步").monospacedDigit()
                }
                .font(.system(size:16 * unit, weight:.semibold))
                .foregroundStyle(.mint)
                Text(verbatim:slide.body)
                    .font(.system(size:22 * unit, weight:.medium))
                    .foregroundStyle(.white)
                    .lineLimit(3).minimumScaleFactor(0.72)
                    .frame(maxWidth:.infinity, maxHeight:.infinity, alignment:.leading)
                    .accessibilityLabel(slide.body)
            }
            .padding(.horizontal,18 * unit).padding(.vertical,14 * unit)
            .frame(width:geo.size.width,height:geo.size.height)
        }
        .background(LinearGradient(colors:[Color(red:0.035,green:0.11,blue:0.21),
                                          Color(red:0.06,green:0.19,blue:0.26)],
                                   startPoint:.topLeading,endPoint:.bottomTrailing))
        .ignoresSafeArea()
    }
}

// Use the visible inline caption itself as AVKit's transition source.
private struct InlineCaption: UIViewRepresentable {
    let captions: CallCaptions
    let text: String
    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 3
        label.font = .preferredFont(forTextStyle:.body)
        label.adjustsFontForContentSizeCategory = true
        label.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        return label
    }
    func updateUIView(_ label: UILabel, context: Context) {
        label.text = text
        captions.anchor = label
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let height = uiView.sizeThatFits(CGSize(width:width,height:CGFloat.greatestFiniteMagnitude)).height
        return CGSize(width:width,height:height)
    }
}

struct CaptionChoice: View {
    @ObservedObject var captions: CallCaptions
    var body: some View {
        if captions.supported {
            Toggle(isOn:$captions.requested) {
                Label("本次共享开启字幕小窗", systemImage:"pip.enter")
            }
            .font(.subheadline.weight(.medium))
            .frame(maxWidth:380, minHeight:44)
            if captions.requested {
                Text("离开首页时尝试开启，可拖到屏幕角落。字幕可能出现在共享画面中。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } else {
            Text("当前设备不支持画中画，可在应用内看回复。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct CaptionPanel: View {
    @ObservedObject var captions: CallCaptions
    var body: some View {
        VStack(alignment:.leading, spacing:6) {
            HStack {
                Label(captions.slide.heading,systemImage:"captions.bubble")
                    .font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer()
                if captions.supported {
                    Button {
                        if captions.phase == .running || captions.phase == .armed { captions.dismiss() }
                        else { captions.start() }
                    } label: {
                        Text(captions.phase == .running ? "关闭字幕小窗" :
                             captions.phase == .armed ? "取消小窗" :
                             captions.phase == .waiting || captions.phase == .starting ? "正在开启…" : "开启字幕小窗")
                            .font(.subheadline.weight(.medium)).frame(minHeight:44)
                    }
                    .disabled(captions.phase == .waiting || captions.phase == .starting)
                }
            }
            InlineCaption(captions:captions,text:captions.slide.body)
                .frame(maxWidth:.infinity,alignment:.leading)
            if let problem = captions.problem {
                Text(problem.title + " 共享仍在继续。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal,16).padding(.bottom,12)
        .frame(maxWidth:380)
        .background(.thinMaterial,in:RoundedRectangle(cornerRadius:18,style:.continuous))
    }
}
