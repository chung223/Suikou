import AVFoundation
import Foundation
import Observation

/// 語音輸入的設定（docs/dictation.md §8）：鍵名兩平台相同
enum DictationSettings {
    static let enabledKey = "dictationEnabled"
    static let hotKeyKey = "dictationHotKey"
    static let polishKey = "dictationPolish"
    static let fixTermsKey = "dictationFixTerms"
    static let voiceEditKey = "dictationVoiceEdit"
    static let appToneKey = "dictationAppTone"
    static let historyKey = "dictationHistory"

    private static var d: UserDefaults { .standard }

    static var enabled: Bool { d.bool(forKey: enabledKey) }

    static var shortcut: DictationShortcut? {
        guard let stored = d.string(forKey: hotKeyKey) else { return .default }
        return stored.isEmpty ? nil : DictationShortcut(stored: stored) ?? .default
    }

    /// 照詞彙表修專有名詞（ChineseTermFix）與中英夾雜的英文詞（EnglishTermFix）：沒設過就開
    static var fixTerms: Bool { d.object(forKey: fixTermsKey) as? Bool ?? true }

    /// 選一段字、用說的改（DictationEditor）：沒設過就開，要能潤飾才有作用
    static var voiceEdit: Bool { d.object(forKey: voiceEditKey) as? Bool ?? true }
    /// 依 App 調潤飾語氣（AppTone）：沒設過就開
    static var appTone: Bool { d.object(forKey: appToneKey) as? Bool ?? true }
    /// 留語音輸入紀錄（§5，預設開）
    static var history: Bool { d.object(forKey: historyKey) as? Bool ?? true }

    /// 沒設過：能潤飾就開（§5）
    @MainActor static var polish: Bool {
        var available = DictationPolisher.isAvailable
        #if DEBUG
        if DictationPolisher.debugGenerate != nil { available = true }   // 驗證用的假 AI
        #endif
        return (d.object(forKey: polishKey) as? Bool ?? true) && available
    }
}

/// 語音輸入（docs/dictation.md）：快捷鍵 → 麥克風 → 即時辨識 → 潤飾 → 打到游標。不開會議、不存成會議紀錄。
@MainActor
@Observable
final class DictationController {
    static let shared = DictationController()

    enum Phase: String { case idle, listening, finishing, polishing }

    private(set) var phase: Phase = .idle
    /// 點一下模式（按下到放開不到 0.35 秒）：持續聽，再按一下才結束
    private(set) var tapMode = false
    /// 定稿的句子＋還沒定稿的那一段
    private(set) var finals: [String] = []
    private(set) var volatileText = ""
    /// 0～1 的音量（提示框的音量條）
    private(set) var level: Float = 0
    /// 最後一次的結果（「複製上一次語音輸入」）；只在記憶體
    private(set) var lastResult: String?
    /// 一句話的提醒或錯誤，1.5 秒後消失
    private(set) var notice: String?
    /// 沒有輔助使用權限、只複製了：提示框多一顆「允許」
    private(set) var noticeNeedsTrust = false

    /// 驗證用（dictatefile）：結果不貼，交給這裡
    var resultSink: ((String) -> Void)?

    static let tapThreshold: TimeInterval = 0.35
    static let maxDuration: Duration = .seconds(300)
    static let finishTimeout: Duration = .seconds(3)
    /// 最大音量低於這個（約 -42 dBFS）就當成沒講話
    static let speechLevel: Float = 0.2

    private var mic: (any MicrophoneInput)?
    private var live: LiveTranscriber?
    private var startTask: Task<Void, Never>?
    private var limitTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var pressedAt: Date?
    private var language: MeetingLanguage = .systemDefault
    /// 按下快捷鍵時選取的文字：有的話說的話是修改要求（§5 選一段字、用說的改）
    private(set) var editTarget: String?
    /// 按下快捷鍵時的前景 App（依 App 調語氣）
    private var targetApp: AppTone.Target?
    #if DEBUG
    /// 驗證用（dictatefile select=…、app=…）：當成選取的文字、前景 App
    var debugSelection: String?
    var debugApp: AppTone.Target?
    #endif
    private let bridge = SampleBridge()
    private var settingsObserver: NSObjectProtocol?

    var text: String { Self.join(finals + [volatileText]) }

    // MARK: 安裝、設定

    func install() {
        DictationHotKey.shared.onDown = { [weak self] in self?.keyDown() }
        DictationHotKey.shared.onUp = { [weak self] in self?.keyUp() }
        DictationHotKey.shared.onEscape = { [weak self] in self?.cancel() }
        DictationPanel.shared.install(self)
        applySettings()
        settingsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DictationController.shared.applySettingsIfChanged() }
        }
    }

    private var appliedEnabled: Bool?
    private var appliedShortcut: DictationShortcut??

    private func applySettingsIfChanged() {
        if appliedEnabled != DictationSettings.enabled || appliedShortcut != .some(DictationSettings.shortcut) { applySettings() }
    }

    /// 打開時登記快捷鍵，並先備好系統的辨識模型（第一次要下載）
    func applySettings() {
        let enabled = DictationSettings.enabled
        let shortcut = DictationSettings.shortcut
        appliedEnabled = enabled
        appliedShortcut = .some(shortcut)
        if enabled {
            DictationHotKey.shared.register(shortcut)
            let language = AppSettings.defaultMeetingLanguage
            Task { try? await LiveTranscriber.ensureAssets(language) }
        } else {
            DictationHotKey.shared.register(nil)
            if phase == .listening { cancel() }
        }
    }

    // MARK: 快捷鍵

    func keyDown() {
        switch phase {
        case .idle:
            pressedAt = Date()
            start()
        case .listening where tapMode:
            stop()
        default:
            break   // 收尾、潤飾中：忽略，不排隊
        }
    }

    func keyUp() {
        guard phase == .listening, let pressedAt else { return }
        self.pressedAt = nil
        if Date().timeIntervalSince(pressedAt) < Self.tapThreshold {
            tapMode = true
        } else {
            stop()
        }
    }

    // MARK: 開始、結束、取消

    /// source：驗證用的音檔；平常是設定裡選的麥克風
    func start(source: (any MicrophoneInput)? = nil) {
        guard phase == .idle else { return }
        if AppModel.shared.recorder.isRecording {
            show(MeetingLanguage.ui(zh: "錄音中，語音輸入先暫停", en: "Recording a meeting, dictation is paused"))
            return
        }
        if source == nil, AVCaptureDevice.authorizationStatus(for: .audio) == .denied {
            show(MeetingLanguage.ui(zh: "隨口沒有麥克風權限", en: "Suikou doesn't have microphone access"), problem: true)
            return
        }
        finals = []
        volatileText = ""
        level = 0
        tapMode = false
        notice = nil
        noticeNeedsTrust = false
        language = AppSettings.defaultMeetingLanguage
        targetApp = AppTone.frontmost()
        editTarget = nil
        if DictationSettings.voiceEdit, DictationEditor.isAvailable,
           let selection = TextInserter.selectedText(), selection.count <= DictationEditor.maxSelection {
            editTarget = selection
        }
        #if DEBUG
        if let debugSelection { editTarget = debugSelection }
        if let debugApp { targetApp = debugApp }
        #endif

        let input = source ?? BeanMicrophoneSource.make(deviceUID: AppSettings.inputDeviceUID)
        let bridge = bridge
        bridge.reset()
        bridge.onLevel = { value in Task { @MainActor in DictationController.shared.updateLevel(value) } }
        input.onSamples = { samples in bridge.push(samples) }
        do {
            try input.start()
        } catch {
            show(MeetingLanguage.ui(zh: "麥克風打不開", en: "Couldn't open the microphone"), problem: true)
            return
        }
        mic = input
        phase = .listening
        DictationHotKey.shared.setEscapeEnabled(true)

        let live = LiveTranscriber(language: language)
        let language = language
        live.onVolatile = { [weak self] text in self?.volatileText = AppSettings.script(text, for: language) }
        live.onFinal = { [weak self] _, _, text in
            let line = AppSettings.script(text, for: language).trimmingCharacters(in: .whitespaces)
            if !line.isEmpty { self?.finals.append(line) }
        }
        self.live = live
        // 辨識器準備好之前收到的聲音先存著，好了再一起送（按下去馬上說的第一個字才不會掉）
        startTask = Task { [weak self] in
            do {
                try await live.start()
                bridge.attach(live.feedHandler)
            } catch {
                log.error("dictation transcriber failed: \(error.localizedDescription, privacy: .public)")
                self?.fail(MeetingLanguage.ui(zh: "語音辨識還沒準備好，稍後再試", en: "Speech recognition isn't ready yet. Try again shortly."))
            }
        }
        limitTask = Task { [weak self] in
            try? await Task.sleep(for: Self.maxDuration)
            if !Task.isCancelled { self?.stop() }
        }
    }

    /// 結束聽：等最後一段定稿（最多 3 秒）→ 潤飾 → 輸出
    func stop() {
        guard phase == .listening else { return }
        phase = .finishing
        tapMode = false
        limitTask?.cancel()
        DictationHotKey.shared.setEscapeEnabled(false)
        mic?.stop()
        mic = nil
        let live = live
        let startTask = startTask
        Task { [weak self] in
            await startTask?.value
            if let live {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { @MainActor in await live.finish() }
                    group.addTask { try? await Task.sleep(for: DictationController.finishTimeout) }
                    await group.next()
                    group.cancelAll()
                }
            }
            await self?.deliver()
        }
    }

    /// Esc、提示框的「取消」：什麼都不打
    func cancel() {
        guard phase == .listening else { return }
        limitTask?.cancel()
        DictationHotKey.shared.setEscapeEnabled(false)
        mic?.stop()
        mic = nil
        let live = live
        self.live = nil
        live?.onVolatile = nil
        live?.onFinal = nil
        Task { await live?.finish() }
        reset()
    }

    private func deliver() async {
        guard phase == .finishing else { return }   // 收尾時辨識器失敗，已經提示過了
        let raw = bridge.peakLevel < Self.speechLevel ? "" : text.trimmingCharacters(in: .whitespacesAndNewlines)
        live = nil
        guard !raw.isEmpty else {
            reset()
            resultSink?("")
            show(MeetingLanguage.ui(zh: "沒聽到聲音", en: "Didn't hear anything"), problem: true)
            return
        }
        var result = raw
        // 先在本機照詞彙表修專有名詞（同音字）與英文詞（拼錯、大小寫、空格），潤飾拿到的就是對的寫法；沒開潤飾也照樣修
        if DictationSettings.fixTerms {
            let glossary = DictationPolisher.glossary
            result = ChineseTermFix.apply(EnglishTermFix.apply(raw, words: glossary).text, terms: glossary).text
        }
        if let target = editTarget {
            await deliverEdit(of: target, instruction: result)
            return
        }
        var polishFailed = false
        if DictationSettings.polish, raw.count >= DictationPolisher.minLength {
            phase = .polishing
            do {
                result = try await DictationPolisher.polish(result, language: language, app: targetApp)
            } catch {
                log.error("dictation polish failed: \(error.localizedDescription, privacy: .public)")
                polishFailed = true
            }
        }
        lastResult = result
        record(result, heard: raw, kind: .dictation)
        reset()
        if let resultSink {
            resultSink(result)
            return
        }
        let outcome = await TextInserter.insert(result)
        if outcome == .copiedOnly {
            show(MeetingLanguage.ui(zh: "已複製，按 ⌘V 貼上", en: "Copied. Press ⌘V to paste."), needsTrust: true)
        } else if polishFailed {
            show(MeetingLanguage.ui(zh: "潤飾失敗，已輸入原文", en: "Polishing failed, typed the original text"), problem: true)
        }
    }

    /// 選了字：說的話當修改要求，AI 改好取代選取的文字；失敗就什麼都不打，原文不動
    private func deliverEdit(of target: String, instruction: String) async {
        phase = .polishing
        let output: String
        do {
            output = try await DictationEditor.rewrite(target, instruction: instruction, language: language)
        } catch {
            log.error("dictation edit failed: \(error.localizedDescription, privacy: .public)")
            reset()
            resultSink?("")
            show(MeetingLanguage.ui(zh: "改寫失敗，原文沒動", en: "Couldn't rewrite it. Your text is unchanged."), problem: true)
            return
        }
        lastResult = output
        record(output, heard: instruction, kind: .edit)
        reset()
        if let resultSink {
            resultSink(output)
            return
        }
        if await TextInserter.insert(output) == .copiedOnly {
            show(MeetingLanguage.ui(zh: "已複製，按 ⌘V 貼上", en: "Copied. Press ⌘V to paste."), needsTrust: true)
        }
    }

    private func fail(_ message: String) {
        limitTask?.cancel()
        DictationHotKey.shared.setEscapeEnabled(false)
        mic?.stop()
        mic = nil
        live = nil
        reset()
        show(message)
    }

    private func reset() {
        phase = .idle
        tapMode = false
        editTarget = nil
        pressedAt = nil
        level = 0
        startTask = nil
        bridge.reset()
    }

    /// 打出去的字記進語音輸入紀錄（設定關掉就不記）
    private func record(_ text: String, heard: String, kind: DictationHistory.Entry.Kind) {
        guard DictationSettings.history else { return }
        DictationHistory.shared.add(text, heard: heard, app: targetApp?.name, kind: kind)
    }

    func copyLast() {
        guard let lastResult else { return }
        TextInserter.copy(lastResult)
    }

    /// 錄音豆的按鈕開始錄音：一定用錄音豆收音（不管麥克風選哪支），再按一次按鈕結束
    func startFromBean() {
        start(source: BeanMicrophoneSource(deviceUID: BeanManager.deviceUID))
    }

    func showNotice(_ message: String) { show(message) }

    /// 出錯的提示每出現一次加一：提示框左右搖一下（SwiftUI-Motion 的 Shake）
    private(set) var problemCount = 0

    private func show(_ message: String, needsTrust: Bool = false, problem: Bool = false) {
        if problem {
            // 等提示框換好內容、站穩了再搖：跟提示同一刻觸發的話，那幾下會被淡入吃掉（實測量不到位移）
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                self?.problemCount += 1
            }
        }
        notice = message
        noticeNeedsTrust = needsTrust
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(needsTrust ? 4 : 1.5))
            if !Task.isCancelled { self?.notice = nil; self?.noticeNeedsTrust = false }
        }
    }

    private func updateLevel(_ value: Float) {
        guard phase == .listening else { return }
        level = value
    }

    // MARK: 文字

    /// 接句子：中文和中文之間不加空白，英數之間加一個
    static func join(_ parts: [String]) -> String {
        var out = ""
        for part in parts.map({ $0.trimmingCharacters(in: .whitespaces) }) where !part.isEmpty {
            if let last = out.last, let first = part.first, needsSpace(last), needsSpace(first) { out += " " }
            out += part
        }
        return out
    }

    private static func needsSpace(_ c: Character) -> Bool {
        c.isASCII && (c.isLetter || c.isNumber || ",.!?;:".contains(c))
    }

    /// 驗證用的狀態
    var debugState: [String: Any] {
        ["phase": phase.rawValue, "tapMode": tapMode, "text": text, "lastResult": lastResult ?? NSNull(),
         "notice": notice ?? NSNull(), "trusted": TextInserter.isTrusted, "enabled": DictationSettings.enabled,
         "hotKey": DictationHotKey.shared.current?.display ?? NSNull(), "hotKeyRegistered": DictationHotKey.shared.isRegistered,
         "hotKeyStatus": Int(DictationHotKey.shared.status), "polish": DictationSettings.polish,
         "polishUnavailable": DictationPolisher.unavailableReason ?? NSNull(), "problemCount": problemCount,
         "editing": editTarget != nil]
    }
}

/// 音訊執行緒 → 辨識器：辨識器還沒好之前先存著；順便算音量（約每 0.07 秒報一次）
final class SampleBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [Float] = []
    private var feed: (([Float]) -> Void)?
    private var levelSamples = 0
    private var levelSum: Float = 0
    private var peak: Float = 0
    var onLevel: ((Float) -> Void)?

    /// 這次聽到的最大音量（0～1）：整段都很小聲就當成沒講話（系統辨識遇到靜音偶爾會冒出一個字）
    var peakLevel: Float {
        lock.lock(); defer { lock.unlock() }
        return peak
    }

    func reset() {
        lock.lock(); defer { lock.unlock() }
        pending = []
        feed = nil
        levelSamples = 0
        levelSum = 0
        peak = 0
    }

    func attach(_ feed: @escaping ([Float]) -> Void) {
        lock.lock()
        let buffered = pending
        pending = []
        self.feed = feed
        lock.unlock()
        if !buffered.isEmpty { feed(buffered) }
    }

    func push(_ samples: [Float]) {
        lock.lock()
        let feed = feed
        if feed == nil, pending.count < 16_000 * 30 { pending += samples }
        for s in samples { levelSum += s * s }
        levelSamples += samples.count
        var report: Float?
        if levelSamples >= 1_100 {
            let rms = (levelSum / Float(levelSamples)).squareRoot()
            report = min(1, max(0, (20 * log10(max(rms, 1e-5)) + 50) / 40))   // -50 dB → 0、-10 dB → 1
            levelSamples = 0
            levelSum = 0
            peak = max(peak, report ?? 0)
        }
        let onLevel = onLevel
        lock.unlock()
        feed?(samples)
        if let report { onLevel?(report) }
    }
}
