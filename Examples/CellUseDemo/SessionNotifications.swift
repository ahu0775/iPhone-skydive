// Modified by f1owerain for iPhone-skydive. See CHANGELOG.md.
import SwiftUI
import UserNotifications

struct NotificationSetup: View {
    let finish: () -> Void
    @State private var requesting = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bannerArrived = false

    var body: some View {
        ScrollView {
            VStack(spacing:24) {
                example
                VStack(spacing:12) {
                    Text("能帮我一下吗？👋")
                        .font(.largeTitle.bold()).tracking(-0.7).accessibilityAddTraits(.isHeader)
                    Text("在其他应用里也能收到回复和协助请求。你可以在设置里选择灵动岛、通知横幅或不弹出。同一条消息只用一种提醒方式。")
                        .foregroundStyle(.secondary).lineSpacing(3)
                        .fixedSize(horizontal:false,vertical:true)
                }
                .multilineTextAlignment(.center).padding(.horizontal,12)
            }.frame(maxWidth:480).padding(24).frame(maxWidth:.infinity)
        }
        .safeAreaInset(edge:.bottom) {
            Button {
                requesting = true
                Task {
                    _ = try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])
                    finish()
                }
            } label: {
                Text("继续").font(.headline).frame(maxWidth:.infinity,minHeight:56)
                    .foregroundStyle(.white).background(Color(red:0.14,green:0.35,blue:0.88),in:RoundedRectangle(cornerRadius:20))
            }
            .disabled(requesting).frame(maxWidth:480).padding(.horizontal,24).padding(.vertical,12)
        }
        .navigationTitle("通知").navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(requesting)
    }

    private var example: some View {
        let visible = reduceMotion || bannerArrived
        return VStack(spacing:14) {
            HStack(spacing:12) {
                Image("SkydiveIcon").resizable().frame(width:42,height:42)
                    .clipShape(RoundedRectangle(cornerRadius:10)).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:3) {
                    HStack(alignment:.firstTextBaseline) {
                        Text(SessionActivity.alertTitle(for:.help)).font(.subheadline.bold())
                        Spacer(minLength:4)
                        Text("现在").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("我需要你的帮助。请先登录这个应用，我才能继续操作。")
                        .font(.subheadline)
                }.fixedSize(horizontal:false,vertical:true)
            }
            .padding(14).background(.regularMaterial,in:RoundedRectangle(cornerRadius:24))
            .shadow(color:.blue.opacity(0.16),radius:10,y:5)
            .accessibilityElement(children:.combine)
            .visualEffect { content, geometry in
                content.offset(y:visible ? 0 : -geometry.size.height - 64)
            }
            Text("通知示例").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
        }
        .padding(.horizontal,12).padding(.vertical,42)
        .background { Image("LaunchSky").resizable().scaledToFill() }
        .clipShape(RoundedRectangle(cornerRadius:32))
        .task {
            guard !bannerArrived else { return }
            if reduceMotion { bannerArrived = true; return }
            // Let the setup screen settle before the example arrives.
            do { try await Task.sleep(for:.milliseconds(550)) } catch { return }
            withAnimation(.spring(duration:0.55,bounce:0.2)) { bannerArrived = true }
        }
    }
}

extension View {
    func notificationExplanation(isPresented: Binding<Bool>, onContinue: @escaping () -> Void) -> some View {
        alert("及时了解 Skydive 何时需要协助", isPresented:isPresented) {
            Button("继续", action:onContinue)
        } message: {
            Text("如果任务无法完成或需要你介入，即使正在使用其他应用，Skydive 也能立即通知你。")
        }
    }
}

struct SessionNotifications: View {
    let inCall: Bool
    init(inCall: Bool = false) { self.inCall = inCall }

    static var preferred: Bool {
        let mode = ReminderMode.load()
        return mode == .banner || (mode == .automatic && !SessionActivity.allowed)
    }

    private static let testNotificationID = "skyphone-test"
    static func clearTest() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers:[testNotificationID])
        center.removeDeliveredNotifications(withIdentifiers:[testNotificationID])
    }

    static func canShowBanner(_ settings: UNNotificationSettings) -> Bool {
        settings.authorizationStatus == .authorized && settings.alertSetting == .enabled && settings.alertStyle != .none
    }

    @AppStorage(ReminderMode.key) private var stored = ""
    @AppStorage(ReminderMode.oldKey) private var legacy = true
    private var mode: ReminderMode { .resolve(stored,wasEnabled:legacy) }
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @State private var explainNotifications = false
    @State private var pendingTest = false
    @State private var blocked = false
    @State private var requestID: UUID?
    @State private var message = ""
    @State private var testNeedsCheck = false

    var body: some View {
        List {
            Section {
                Picker("文字提醒方式", selection: Binding<ReminderMode>(
                    get: { mode },
                    set: { value in
                        guard value != mode else { return }
                        Self.clearTest()
                        requestID = nil
                        pendingTest = false
                        testNeedsCheck = false
                        message = ""
                        stored = value.rawValue
                        if value == .banner || (value == .automatic && !SessionActivity.allowed) {
                            request(test:false)
                        }
                    }
                )) {
                    ForEach(ReminderMode.allCases,id:\.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("文字提醒方式")
            } footer: {
                Text(mode.detail + " 选择自动保存。切换方式不改变语音、字幕和消息记录。")
            }
            Section {
                if mode.canUseBanner && !inCall {
                    Button("发送测试通知") { request(test:true) }
                }
                if !message.isEmpty { Text(message).font(.subheadline) }
            } footer: {
                if mode.canUseBanner {
                    Text(inCall ? "会话中可以切换提醒方式。结束会话后可发送测试通知。" :
                         "通知中心只保留最新的会话横幅，返回或结束会话时清除。锁定屏幕可能显示预览。")
                } else if mode == .island {
                    Text("是否展开由 iOS 决定。关闭实时活动后将不会收到顶部文字提醒。")
                }
            }
            .disabled(requestID != nil)
            .task(id:requestID) {
                guard let id = requestID else { return }
                do { try await Task.sleep(for:.seconds(15)) } catch { return }
                guard requestID == id else { return }
                requestID = nil
                message = "仍在等待 iOS 响应。请在设置中检查通知权限后重试。"
                blocked = true
            }
            if blocked && mode.canUseBanner {
                Section {
                    Button("打开通知设置") {
                        if let url = URL(string:UIApplication.openNotificationSettingsURLString) {
                            openURL(url)
                        }
                    }
                } header: {
                    Text("请在设置中允许通知并开启“横幅”。")
                }
            }
        }
        .notificationExplanation(isPresented:$explainNotifications) {
            request(test:pendingTest, explained:true)
        }
        .navigationTitle("通知")
        .navigationBarTitleDisplayMode(.inline)
        .task(id:phase) {
            guard phase == .active else { return }
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard !Task.isCancelled else { return }
            blocked = settings.authorizationStatus != .notDetermined && !Self.canShowBanner(settings)
            guard testNeedsCheck else { return }
            let pending = await center.pendingNotificationRequests()
            guard !Task.isCancelled, !pending.contains(where: { $0.identifier == Self.testNotificationID }) else { return }
            let delivered = await center.deliveredNotifications()
            guard !Task.isCancelled, requestID == nil else { return }
            testNeedsCheck = false
            if delivered.contains(where: { $0.request.identifier == Self.testNotificationID }) {
                message = "测试通知已送达通知中心。如果专注模式已开启却没看到横幅，请在“设置 → 专注模式 → 当前模式 → App”中允许 Skydive。"
            } else {
                message = "通知中心没有找到测试通知。可以选择“仅灵动岛”或检查通知权限。"
            }
        }
    }

    private func request(test: Bool, explained: Bool = false) {
        let id = UUID()
        requestID = id
        message = ""
        testNeedsCheck = false
        Task {
            defer { if requestID == id { requestID = nil } }
            let center = UNUserNotificationCenter.current()
            do {
                if !explained {
                    let current = await center.notificationSettings()
                    guard requestID == id else { return }
                    if current.authorizationStatus == .notDetermined {
                        pendingTest = test
                        explainNotifications = true
                        return
                    }
                }
                let allowed = try await center.requestAuthorization(options:[.alert,.sound])
                let settings = await center.notificationSettings()
                guard requestID == id else { return }
                blocked = !allowed || !Self.canShowBanner(settings)
                SupportTrace.log(.alert,"通知权限检查返回",blocked ? .warning : .info,
                    [.accepted:allowed ? 1 : 0,.available:blocked ? 0 : 1])
                guard !blocked else { return }
                guard test, !inCall, mode.canUseBanner else { return }
                let content = UNMutableNotificationContent()
                content.interruptionLevel = .active
                content.title = "Skydive"
                content.body = "测试通知已送达。"
                content.sound = .default
                center.removeDeliveredNotifications(withIdentifiers:[Self.testNotificationID])
                try await center.add(UNNotificationRequest(
                    identifier:Self.testNotificationID, content:content,
                    trigger:UNTimeIntervalNotificationTrigger(timeInterval:5,repeats:false)
                ))
                guard requestID == id, !inCall, mode.canUseBanner else { Self.clearTest(); return }
                SupportTrace.log(.alert,"测试通知已提交，等待人工核对")
                testNeedsCheck = true
                message = "请立即切换到其他应用。测试通知将在 5 秒后发送。"
            } catch {
                guard requestID == id else { return }
                SupportTrace.failure(.alert,"设置通知失败",error)
                message = "无法设置通知，请重试。"
            }
        }
    }
}
