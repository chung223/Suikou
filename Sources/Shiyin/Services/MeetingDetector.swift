import AppKit
import CoreAudio
import SwiftUI

/// 偵測線上會議（design §21.7、R19.4、D31）：已知的會議 app 開始用麥克風、拾音沒在錄音時提醒開始；
/// 錄音期間用過麥克風的會議 app 都停了，提醒停止。只提醒，不自動開始或停止
@MainActor
final class MeetingDetector {
    struct MeetingApp: Equatable {
        var bundleID: String      // 已知名單裡的 ID（helper 程序也歸到主程式）
        var name: String
    }

    enum Prompt: Equatable {
        case start(MeetingApp)
        case stop(MeetingApp)
    }

    /// 已知的會議 app
    nonisolated static let meetingApps: [String: String] = [
        "us.zoom.xos": "Zoom", "com.microsoft.teams2": "Microsoft Teams", "com.microsoft.teams": "Microsoft Teams",
        "Cisco-Systems.Spark": "Webex", "com.cisco.webexmeetingsapp": "Webex", "com.apple.FaceTime": "FaceTime",
        "com.tinyspeck.slackmacgap": "Slack", "jp.naver.line.mac": "LINE", "com.hnc.Discord": "Discord",
    ]
    /// 瀏覽器：可能在開 Google Meet
    nonisolated static let browsers: [String: String] = [
        "com.google.Chrome": "Chrome", "com.apple.Safari": "Safari", "com.microsoft.edgemac": "Edge",
        "company.thebrowser.Browser": "Arc", "org.mozilla.firefox": "Firefox", "com.brave.Browser": "Brave",
    ]
    static let mutedKey = "meetingDetectionMuted"

    /// 要提醒時呼叫（AppModel 決定用通知還是浮動視窗）
    var onPrompt: ((Prompt) -> Void)?
    /// 現在有會議 app 在用麥克風（R95：倒數完時會議又開始了就不停止）
    var meetingAppActive: Bool { !activeSince.isEmpty }
    var isRecording: () -> Bool = { false }

    private var timer: Timer?
    private var started = false
    private var defaultsObserver: NSObjectProtocol?
    private var activeSince: [String: Date] = [:]
    private var inactiveSince: [String: Date] = [:]
    private var promptedThisCall: Set<String> = []
    private var usedDuringRecording: Set<String> = []
    private var stopPrompted = false
    /// 背景正在查哪些程序在用麥克風（查完才跑這一次 tick 的判斷）
    private var querying = false
    /// 查 Core Audio 的程序物件是跨程序的呼叫，每次 20～40 毫秒，放在背景（design §21.7）；一次只查一個
    private static let queryQueue = DispatchQueue(label: "men.chung.suikou.meeting-detector", qos: .utility)
    #if DEBUG
    /// shiyinctl meetingapp：模擬某個 app 開始、停止用麥克風
    var simulated: [String: Bool] = [:]
    #endif

    static var enabled: Bool { UserDefaults.standard.object(forKey: AppSettings.meetingDetectionKey) == nil
        ? true : UserDefaults.standard.bool(forKey: AppSettings.meetingDetectionKey) }

    static var muted: [String] { UserDefaults.standard.stringArray(forKey: mutedKey) ?? [] }

    static func mute(_ bundleID: String) {
        var list = muted
        if !list.contains(bundleID) { list.append(bundleID) }
        UserDefaults.standard.set(list, forKey: mutedKey)
    }

    static func unmute(_ bundleID: String) {
        UserDefaults.standard.set(muted.filter { $0 != bundleID }, forKey: mutedKey)
    }

    static func displayName(_ bundleID: String) -> String {
        meetingApps[bundleID] ?? browsers[bundleID].map { String(localized: "\($0)（可能是 Google Meet）") } ?? bundleID
    }

    func start() {
        guard !started else { return }
        started = true
        // 設定裡打開、關掉偵測（@AppStorage 寫進 UserDefaults）時重新判斷要不要跑 Timer
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshTimer() }
        }
        refreshTimer()
    }

    /// 每 2 秒的 tick 要不要跑：偵測打開時要；關掉時只要還有上次留下的狀態（通話中的 app、錄音期間用過的 app、
    /// 已經提醒過停止）就繼續跑到清乾淨，「會議結束」的提醒、倒數時看的 meetingAppActive 才跟原本一樣。
    /// 關掉而且什麼都沒有時 tick 不會改任何東西
    static func needsTick(enabled: Bool, pending: Bool) -> Bool { enabled || pending }

    private func refreshTimer() {
        let pending = !activeSince.isEmpty || !inactiveSince.isEmpty || !promptedThisCall.isEmpty
            || !usedDuringRecording.isEmpty || stopPrompted
        let needed = Self.needsTick(enabled: Self.enabled, pending: pending)
        if needed, timer == nil {
            let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.tick()
                    self?.refreshTimer()
                }
            }
            timer.tolerance = 0.2
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else if !needed, let timer {
            timer.invalidate()
            self.timer = nil
        }
    }

    /// 時間、錄不錄音照原本在查之前取；查程序在背景，查完回主執行緒判斷（最多晚一次查詢的時間，幾十毫秒）。
    /// 上一次還沒查完時這一次跳過（原本主執行緒卡住時 Timer 也是晚到、不補跑）
    private func tick() {
        let now = Date()
        let recording = isRecording()
        guard Self.enabled else { return evaluate(now: now, recording: recording, using: []) }
        guard !querying else { return }
        querying = true
        Self.queryQueue.async { [weak self] in
            let running = Self.runningMeetingApps()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.querying = false
                    self.evaluate(now: now, recording: recording, using: self.withSimulated(running))
                    self.refreshTimer()
                }
            }
        }
    }

    private func evaluate(now: Date, recording: Bool, using: Set<String>) {
        for bundle in Set(activeSince.keys).union(using) {
            if using.contains(bundle) {
                inactiveSince[bundle] = nil
                if activeSince[bundle] == nil { activeSince[bundle] = now }
                if recording { usedDuringRecording.insert(bundle) }
                // 持續用麥克風 5 秒、這次通話還沒提醒過、沒有選「不要再提醒」
                if !recording, !promptedThisCall.contains(bundle), !Self.muted.contains(bundle),
                   now.timeIntervalSince(activeSince[bundle]!) >= 5 {
                    promptedThisCall.insert(bundle)
                    log.info("meeting app started using the microphone: \(bundle, privacy: .public)")
                    onPrompt?(.start(MeetingApp(bundleID: bundle, name: Self.displayName(bundle))))
                }
            } else {
                // 停止用麥克風 10 秒才算這次通話結束
                if inactiveSince[bundle] == nil { inactiveSince[bundle] = now }
                if now.timeIntervalSince(inactiveSince[bundle]!) >= 10 {
                    activeSince[bundle] = nil
                    inactiveSince[bundle] = nil
                    promptedThisCall.remove(bundle)
                }
            }
        }
        if recording {
            // 錄音期間用過麥克風的會議 app 都停了 10 秒：會議好像結束了
            if !stopPrompted, let any = usedDuringRecording.first, usedDuringRecording.allSatisfy({ activeSince[$0] == nil }) {
                stopPrompted = true
                log.info("meeting apps stopped using the microphone")
                onPrompt?(.stop(MeetingApp(bundleID: any, name: Self.displayName(any))))
            }
        } else {
            usedDuringRecording = []
            stopPrompted = false
        }
    }

    /// 正在用麥克風的已知會議 app（拾音自己、系統程序不算）。只查 Core Audio，不碰主執行緒的狀態，在背景呼叫
    private nonisolated static func runningMeetingApps() -> Set<String> {
        var result = Set<String>()
        for object in processObjects() {
            guard isRunningInput(object), let bundle = bundleID(object) else { continue }
            if let known = known(bundle) { result.insert(known) }
        }
        return result
    }

    /// 查到的加上 DEBUG 模擬的 app（meetingapp）
    private func withSimulated(_ running: Set<String>) -> Set<String> {
        var result = running
        #if DEBUG
        // 模擬的 app 也經過同一套對照（helper 程序歸到主程式）
        for (bundle, on) in simulated {
            guard let known = Self.known(bundle) else { continue }
            if on { result.insert(known) } else { result.remove(known) }
        }
        #endif
        return result
    }

    /// 正在用麥克風的 app（design §45.2、R57.2）：瀏覽器、找不到是誰時，被佔住的提示建議改用 Chrome
    struct MicrophoneUser: Equatable {
        var name: String
        var isBrowser: Bool
        /// Mac 上的通話（iPhone 轉接的電話、FaceTime，design §45.5、R57.7）
        var isCall = false
    }

    /// Mac 上的通話最優先，其次是已知的會議 app、瀏覽器，再其次是其他一般的 app；拾音自己、系統的背景程序不算。都沒有回傳 nil
    func microphoneUser() -> MicrophoneUser? {
        var known: MicrophoneUser?, other: MicrophoneUser?
        #if DEBUG
        // 模擬的 app（meetingapp）
        for (bundle, on) in simulated.sorted(by: { $0.key < $1.key }) where on {
            guard let user = Self.microphoneUser(bundle: bundle) else { continue }
            if user.isCall { return user }
            if known == nil { known = user }
        }
        #endif
        let own = ProcessInfo.processInfo.processIdentifier
        for object in Self.processObjects() {
            guard Self.isRunningInput(object), let pid = Self.pid(object), pid != own else { continue }
            let bundle = Self.bundleID(object) ?? ""
            guard bundle != Bundle.main.bundleIdentifier else { continue }   // 另一份拾音
            if let user = Self.microphoneUser(bundle: bundle) {
                // 聲音變 0 是通話開的語音處理，同時開著會議 app 也一樣（design §45.5）
                if user.isCall { return user }
                if known == nil { known = user }
            } else if other == nil, let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
                      let name = app.localizedName {
                other = MicrophoneUser(name: name, isBrowser: false)
            }
        }
        return known ?? other
    }

    /// Mac 上的通話、已知的會議 app、瀏覽器。通話由系統的 avconferenced 收音（GitHub #11 的 log）；
    /// Safari 的網頁由 WebKit 的 GPU 程序收音（GitHub #4 的 log）
    static func microphoneUser(bundle: String) -> MicrophoneUser? {
        if bundle == "com.apple.avconferenced" { return MicrophoneUser(name: "avconferenced", isBrowser: false, isCall: true) }
        if bundle == "com.apple.WebKit.GPU" { return MicrophoneUser(name: "Safari", isBrowser: true) }
        guard let known = known(bundle) else { return nil }
        if let name = meetingApps[known] { return MicrophoneUser(name: name, isBrowser: false) }
        return browsers[known].map { MicrophoneUser(name: $0, isBrowser: true) }
    }

    /// 已知名單裡的 ID：完全相同，或是它的 helper（前綴相同，例如 com.google.Chrome.helper）
    nonisolated static func known(_ bundle: String) -> String? {
        let all = Array(meetingApps.keys) + Array(browsers.keys)
        return all.first { bundle == $0 || bundle.hasPrefix($0 + ".") }
    }

    // MARK: Core Audio 的程序物件（macOS 14.2+，不需要權限）

    private nonisolated static func processObjects() -> [AudioObjectID] {
        AudioHAL.objects(AudioHAL.system, kAudioHardwarePropertyProcessObjectList)
    }

    private nonisolated static func isRunningInput(_ object: AudioObjectID) -> Bool {
        (AudioHAL.value(object, kAudioProcessPropertyIsRunningInput, as: UInt32.self) ?? 0) != 0
    }

    private static func pid(_ object: AudioObjectID) -> pid_t? {
        AudioHAL.value(object, kAudioProcessPropertyPID, as: pid_t.self)
    }

    private nonisolated static func bundleID(_ object: AudioObjectID) -> String? {
        AudioHAL.string(object, kAudioProcessPropertyBundleID).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// 沒有通知權限時的提醒：不搶焦點的小浮動視窗，右上角，30 秒後自己收起（design §21.7）
@MainActor
final class MeetingPromptPanel {
    static let shared = MeetingPromptPanel()
    private var panel: NSPanel?
    private var closeTask: Task<Void, Never>?
    #if DEBUG
    /// -debugQuietPrompts YES：不顯示（驗證時不要跳到使用者的畫面上），只記下目前的提醒
    private(set) var current: MeetingDetector.Prompt?
    var quiet: Bool { UserDefaults.standard.bool(forKey: "debugQuietPrompts") }
    #endif
    /// 目前提醒的按鈕動作（DEBUG 的 meetingaction 也用）
    private(set) var actions: [String: () -> Void] = [:]
    /// 開著的是定時停止的倒數（R110.3）：按鈕、改定時時收起
    private(set) var showsStopTimer = false

    /// prompt 是 nil：定時停止的倒數（R110.3）
    func show(_ prompt: MeetingDetector.Prompt?, actions: [(id: String, title: String, action: () -> Void)], message: String) {
        close()
        showsStopTimer = prompt == nil
        var map: [String: () -> Void] = [:]
        for item in actions { map[item.id] = { [weak self] in self?.close(); item.action() } }
        self.actions = map
        #if DEBUG
        current = prompt
        if quiet { return }
        #endif
        let content = MeetingPromptView(message: message, buttons: actions.map { item in (item.title, map[item.id]!) })
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 120),
                            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        // 標題列是透明的（只為了圓角和陰影），內容不用避開它，不然上面會多一塊空白
        let hosting = NSHostingView(rootView: content)
        hosting.safeAreaRegions = []
        panel.contentView = hosting
        panel.setContentSize(panel.contentView!.fittingSize)
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.maxX - panel.frame.width - 16, y: screen.maxY - panel.frame.height - 16))
        }
        panel.orderFrontRegardless()
        self.panel = panel
        closeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }

    func perform(_ id: String) { actions[id]?() }

    func close() {
        closeTask?.cancel()
        panel?.orderOut(nil)
        panel = nil
        actions = [:]
        showsStopTimer = false
        #if DEBUG
        current = nil
        #endif
    }
}

private struct MeetingPromptView: View {
    let message: String
    let buttons: [(String, () -> Void)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(message, systemImage: "waveform.circle.fill")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                ForEach(Array(buttons.enumerated()), id: \.offset) { index, button in
                    if index == buttons.count - 1 {
                        Button(button.0, action: button.1).buttonStyle(.borderedProminent).tint(.celadonFill)
                    } else {
                        Button(button.0, action: button.1)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 360)
        .tint(.celadonTint)
    }
}
