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
    static let taiwanModelKey = "dictationTaiwanModel"
    static let polishEngineKey = "dictationPolishEngine"
    static let outputLanguageKey = "dictationOutputLanguage"
    static let translateHotKeyKey = "dictationTranslateHotKey"
    static let translateLanguageKey = "dictationTranslateLanguage"

    private static var d: UserDefaults { .standard }

    static var enabled: Bool { d.bool(forKey: enabledKey) }

    static var shortcut: DictationShortcut? {
        guard let stored = d.string(forKey: hotKeyKey) else { return .default }
        return stored.isEmpty ? nil : DictationShortcut(stored: stored) ?? .default
    }

    /// 翻譯用的快捷鍵（§2）：沒設過、清掉、跟平常那顆一樣都是 nil
    static var translateShortcut: DictationShortcut? {
        guard let stored = d.string(forKey: translateHotKeyKey), let shortcut = DictationShortcut(stored: stored) else { return nil }
        if let main = Self.shortcut, main.sameKeys(as: shortcut) { return nil }
        return shortcut
    }

    /// 照詞彙表修專有名詞（ChineseTermFix）與中英夾雜的英文詞（EnglishTermFix）：沒設過就開
    static var fixTerms: Bool { d.object(forKey: fixTermsKey) as? Bool ?? true }

    /// 選一段字、用說的改（DictationEditor）：沒設過就開，要能潤飾才有作用
    static var voiceEdit: Bool { d.object(forKey: voiceEditKey) as? Bool ?? true }
    /// 依 App 調潤飾語氣（AppTone）：沒設過就開
    static var appTone: Bool { d.object(forKey: appToneKey) as? Bool ?? true }
    /// 留語音輸入紀錄（§5，預設開）
    static var history: Bool { d.object(forKey: historyKey) as? Bool ?? true }
    /// 用台灣版辨識模型（§4）；要先匯入模型才有作用，匯入成功時自動打開
    static var taiwanModel: Bool { d.bool(forKey: taiwanModelKey) }

    /// 沒設過：能潤飾就開（§5）
    @MainActor static var polish: Bool {
        (d.object(forKey: polishKey) as? Bool ?? true) && DictationPolisher.isAvailable
    }
    /// 潤飾在這台 Mac 上做還是用 API：兩種都能用時才看這個，沒選過是 nil
    static var polishEngine: DictationPolisher.Engine? {
        d.string(forKey: polishEngineKey).flatMap(DictationPolisher.Engine.init)
    }
    /// 翻成哪種語言再打（§5）；nil 是照說的話打
    static var outputLanguage: AITranslateTarget? {
        d.string(forKey: outputLanguageKey).flatMap(AITranslateTarget.init)
    }
    /// 按翻譯那顆快捷鍵時翻成哪種語言：沒選過用清單第一個（說中文時是英文）
    @MainActor static var translateLanguage: AITranslateTarget? {
        pickTranslateLanguage(d.string(forKey: translateLanguageKey), from: AITranslateTarget.choices(for: AppSettings.defaultMeetingLanguage))
    }
    static func pickTranslateLanguage(_ stored: String?, from choices: [AITranslateTarget]) -> AITranslateTarget? {
        choices.first { $0.rawValue == stored } ?? choices.first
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
    /// 這次是按哪一顆開始的：另一顆的放開不算
    private var pressedKey = DictationKey.main
    /// 這次要翻成哪種語言再打（開始聽的時候決定）；nil 是照說的話打
    private(set) var outputTarget: AITranslateTarget?
    private var language: MeetingLanguage = .systemDefault
    /// 按下快捷鍵時選取的文字：有的話說的話是修改要求（§5 選一段字、用說的改）
    private(set) var editTarget: String?
    /// 按下快捷鍵時的前景 App（依 App 調語氣）
    private var targetApp: AppTone.Target?
    #if DEBUG
    /// 驗證用（dictatefile select=…、app=…）：當成選取的文字、前景 App
    var debugSelection: String?
    /// 驗證用：最後一次兩個辨識器各自的結果與台灣版花的時間（dictatefile 寫進輸出）
    var debugASR: [String: Any] = [:]
    var debugApp: AppTone.Target?
    /// 驗證用的計時（dictatefile 輸出）：放開的時間、等系統辨識收尾花多久
    private var debugStoppedAt: Date?
    private var debugFinishMs = 0

    /// 放開到要貼上（或交給 resultSink）花多久
    private func debugMarkDelivered() {
        if let debugStoppedAt { debugASR["deliverMs"] = Self.ms(since: debugStoppedAt) }
    }
    #endif
    private let bridge = SampleBridge()
    /// 放開時提早送出的台灣版辨識（startEarlyTaiwan）；taiwanLast 留著最後一個，下一次要等它停了才送
    private var taiwanTask: Task<TaiwanRun?, Never>?
    private var taiwanLast: Task<TaiwanRun?, Never>?
    /// 這次用的台灣版模型資料夾（nil＝系統辨識）
    private var taiwanDirectory: URL?
    private var settingsObserver: NSObjectProtocol?

    var text: String { Self.join(finals + [volatileText]) }

    // MARK: 安裝、設定

    func install() {
        DictationHotKey.shared.onDown = { [weak self] in self?.keyDown($0) }
        DictationHotKey.shared.onUp = { [weak self] in self?.keyUp($0) }
        DictationHotKey.shared.onEscape = { [weak self] in self?.cancel() }
        DictationPanel.shared.install(self)
        applySettings()
        TaiwanASRModel.shared.startAutoUpdate()   // 語音輸入沒開，開會的即時逐字稿也可能在用
        settingsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DictationController.shared.applySettingsIfChanged() }
        }
    }

    private var appliedEnabled: Bool?
    private var appliedShortcut: DictationShortcut??
    private var appliedTranslateShortcut: DictationShortcut?

    private func applySettingsIfChanged() {
        if appliedEnabled != DictationSettings.enabled || appliedShortcut != .some(DictationSettings.shortcut)
            || appliedTranslateShortcut != DictationSettings.translateShortcut { applySettings() }
    }

    /// 打開時登記快捷鍵，並先備好系統的辨識模型（第一次要下載）
    func applySettings() {
        let enabled = DictationSettings.enabled
        let shortcut = DictationSettings.shortcut
        appliedEnabled = enabled
        let translateShortcut = DictationSettings.translateShortcut
        appliedShortcut = .some(shortcut)
        appliedTranslateShortcut = translateShortcut
        if enabled {
            // 兩顆對調時，先放掉再登記才不會說被佔用
            DictationHotKey.shared.register(nil, for: .translate)
            DictationHotKey.shared.register(shortcut)
            DictationHotKey.shared.register(translateShortcut, for: .translate)
            let language = AppSettings.defaultMeetingLanguage
            Task { try? await LiveTranscriber.ensureAssets(language) }
            warmTables()
        } else {
            for key in DictationKey.allCases { DictationHotKey.shared.register(nil, for: key) }
            if phase == .listening { cancel() }
        }
    }

    private var warmedEnglish = false
    private var warmedScript = false

    /// 在背景先讀字表（各只讀一次），第一次語音輸入不用在主執行緒等：
    /// 英文單字表（約 60 萬位元組，static let）只在開了詞彙修正時讀；繁簡字表（1.1 MB，有鎖）只在用台灣版模型時讀。
    /// 台灣版模型本身（241 MB）不先載入，照舊按下快捷鍵才載
    private func warmTables() {
        if DictationSettings.fixTerms, !warmedEnglish {
            warmedEnglish = true
            Task.detached(priority: .utility) { _ = EnglishTermFix.bundledIsEnglishWord }
        }
        if TaiwanASRModel.activeDirectory != nil, !warmedScript {
            warmedScript = true
            Task.detached(priority: .utility) { _ = try? ChineseScript.tables() }
        }
    }

    // MARK: 快捷鍵

    func keyDown(_ key: DictationKey = .main) {
        switch phase {
        case .idle:
            pressedAt = Date()
            pressedKey = key
            start(translating: key == .translate)
        case .listening where tapMode:   // 哪一顆都能結束；要不要翻譯看開始的那一顆
            stop()
        default:
            break   // 收尾、潤飾中：忽略，不排隊
        }
    }

    func keyUp(_ key: DictationKey = .main) {
        guard phase == .listening, key == pressedKey, let pressedAt else { return }
        self.pressedAt = nil
        if Date().timeIntervalSince(pressedAt) < Self.tapThreshold {
            tapMode = true
        } else {
            stop()
        }
    }

    // MARK: 開始、結束、取消

    /// source：驗證用的音檔；平常是設定裡選的麥克風。translating：按的是翻譯用的快捷鍵
    func start(source: (any MicrophoneInput)? = nil, translating: Bool = false) {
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
        outputTarget = translating ? DictationSettings.translateLanguage : DictationSettings.outputLanguage

        // 先開麥克風，再讀選取的文字（輔助使用最多等 0.3 秒）與 Keychain：這段時間說的話才不會漏掉。
        // 收到的聲音先存在 bridge，辨識器好了一起送；膠囊要等 editTarget 決定後才切到「聽」，顯示的字不會閃
        let input = source ?? BeanMicrophoneSource.make(deviceUID: AppSettings.inputDeviceUID)
        let bridge = bridge
        bridge.reset()
        // 台灣版辨識（§4）：先載入，放開時整段送進去；錄下這次的聲音
        taiwanDirectory = TaiwanASRModel.activeDirectory
        bridge.keepsRecording = taiwanDirectory != nil
        if let dir = taiwanDirectory { Task.detached { _ = try? await TaiwanASR.shared.prepare(dir) } }
        bridge.onLevel = { value in Task { @MainActor in DictationController.shared.updateLevel(value) } }
        input.onSamples = { samples in bridge.push(samples) }
        var micFailed = false
        do {
            try input.start()
        } catch {
            micFailed = true
        }

        targetApp = AppTone.frontmost()
        editTarget = nil
        // 按翻譯的那顆就是要打外語：有選字也不當成修改要求，翻好直接取代選取的字
        if !translating, DictationSettings.voiceEdit, DictationEditor.isAvailable,
           let selection = TextInserter.selectedText(), selection.count <= DictationEditor.maxSelection {
            editTarget = selection
        }
        #if DEBUG
        if let debugSelection, !translating { editTarget = debugSelection }
        if let debugApp { targetApp = debugApp }
        #endif

        if micFailed {
            show(MeetingLanguage.ui(zh: "麥克風打不開", en: "Couldn't open the microphone"), problem: true)
            return
        }
        mic = input
        phase = .listening
        // 說話的時候先把潤飾的模型備好，放開就能用
        if editTarget == nil, language == .zh, DictationSettings.polish, DictationPolisher.engine == .local { AppleModel.prewarm() }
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
        #if DEBUG
        debugStoppedAt = Date()
        #endif
        startEarlyTaiwan()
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
            #if DEBUG
            if let self, let stoppedAt = self.debugStoppedAt { self.debugFinishMs = Self.ms(since: stoppedAt) }
            #endif
            await self?.deliver()
        }
    }

    /// 放開時先拿錄音送台灣版辨識，跟等系統辨識收尾（最多 3 秒）同時跑。
    /// 只是提早算：deliver 照原本的時間點、原本的條件再取一次錄音，樣本數一樣（錄音只會往後加）才用這份結果，
    /// 不一樣（停麥克風後又進來最後一包）就照原本的做法重算，結果跟一前一後跑逐字相同
    private func startEarlyTaiwan() {
        guard let dir = taiwanDirectory else { return }
        let bridge = bridge
        let previous = taiwanLast
        let task = Task { @MainActor () -> TaiwanRun? in
            // 等麥克風佇列上可能還在排的最後一包先進來，取到的通常就是完整的錄音
            try? await Task.sleep(for: .milliseconds(30))
            // 被取消（出錯、重來）或很小聲（deliver 不會送台灣版）就不算；跟 reset 都在主執行緒，不會取到清掉一半的
            guard !Task.isCancelled, bridge.peakLevel >= Self.speechLevel else { return nil }
            let samples = bridge.peekRecording()
            // 上一次被取消、還沒停下來的辨識先跑完：同一個模型一次只算一段，跟原本一樣
            _ = await previous?.value
            guard !Task.isCancelled else { return nil }
            let began = Date()
            let output: Result<String?, any Error>
            do {
                output = .success(try await TaiwanASR.shared.transcribe(samples, directory: dir))
            } catch {
                output = .failure(error)
            }
            return TaiwanRun(samples: samples.count, output: output, ms: Self.ms(since: began))
        }
        taiwanTask = task
        taiwanLast = task
    }

    private struct TaiwanRun {
        var samples: Int
        var output: Result<String?, any Error>
        var ms: Int
    }

    private static func ms(since date: Date) -> Int { Int(Date().timeIntervalSince(date) * 1000) }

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
        let quiet = bridge.peakLevel < Self.speechLevel
        let system = quiet ? "" : text.trimmingCharacters(in: .whitespacesAndNewlines)
        live = nil
        var raw = system
        var taiwanOutput = ""
        // 台灣版辨識：整段錄音送進去，標點從系統辨識搬過來；失敗、太短太長、辨識出空的就照用系統辨識
        if !quiet, let dir = taiwanDirectory {
            // 放開時已經提早送出的那一份（startEarlyTaiwan）：先等它好，再照原本的時間點取錄音
            let waitBegan = Date()
            let early = await taiwanTask?.value
            let waitMs = Self.ms(since: waitBegan)
            let samples = bridge.takeRecording()
            let began = Date()
            let result: Result<String?, any Error>
            let reused = early != nil && early?.samples == samples.count
            if reused, let early {
                result = early.output
            } else {
                do {
                    result = .success(try await TaiwanASR.shared.transcribe(samples, directory: dir))
                } catch {
                    result = .failure(error)
                }
            }
            switch result {
            case .success(let output):
                if let output, !output.isEmpty {
                    taiwanOutput = output
                    // 跟會議轉錄的 Qwen 一樣套語言的用字修正（「里」→「裡」這類），簡體介面再轉回簡體
                    let taiwan = AppSettings.script(language.profile.fixScript(output), for: language)
                    raw = system.isEmpty ? taiwan : PunctuationTransfer.apply(from: system, to: taiwan)
                }
            case .failure(let error):
                log.error("taiwan asr failed: \(error.localizedDescription, privacy: .public)")
            }
            #if DEBUG
            // taiwanMs：辨識本身花的時間；taiwanWaitMs：系統辨識收尾後還要等台灣版多久（平行跑省下的就看這個）
            debugASR = ["system": system, "taiwan": raw, "taiwanOutput": taiwanOutput, "samples": samples.count,
                        "taiwanMs": reused ? (early?.ms ?? 0) : Self.ms(since: began),
                        "taiwanWaitMs": reused ? waitMs : waitMs + Self.ms(since: began), "taiwanEarly": reused]
            #endif
        } else {
            #if DEBUG
            debugASR = ["system": system]
            #endif
        }
        #if DEBUG
        debugASR["finishMs"] = debugFinishMs
        #endif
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
        // 潤飾、翻譯沒做成時要說的話；problem 是左右搖一下的那種
        var trouble: (text: String, problem: Bool)?
        #if DEBUG
        let polishBegan = Date()
        #endif
        switch DictationSettings.polish ? DictationPolisher.engine : nil {
        case .local where language == .zh:
            phase = .polishing
            let polished = await DictationPolisher.polishLocally(result, language: language)
            result = polished.text
            if let problem = polished.problem {
                log.info("dictation local polish: \(problem.rawValue, privacy: .public)")
                trouble = (problem == .tooLong ? MeetingLanguage.ui(zh: "這段太長，只做了簡單整理", en: "Too long to polish, only tidied up")
                                               : MeetingLanguage.ui(zh: "沒潤飾好，只做了簡單整理", en: "Couldn't polish it, only tidied up"), false)
            }
            #if DEBUG
            debugASR["polish"] = polished.problem?.rawValue ?? "ok"
            #endif
        case .api where raw.count >= DictationPolisher.minLength:
            phase = .polishing
            do {
                result = try await DictationPolisher.polish(result, language: language, app: targetApp)
            } catch {
                log.error("dictation polish failed: \(error.localizedDescription, privacy: .public)")
                trouble = (MeetingLanguage.ui(zh: "潤飾失敗，已輸入原文", en: "Polishing failed, typed the original text"), true)
            }
        default: break
        }
        #if DEBUG
        debugASR["polishMs"] = Self.ms(since: polishBegan)
        #endif
        if let target = outputTarget {
            phase = .polishing
            #if DEBUG
            let translateBegan = Date()
            #endif
            do {
                result = try await DictationTranslator.translate(result, from: language, to: target)
            } catch {
                log.error("dictation translate failed: \(String(describing: error), privacy: .public)")
                trouble = (error as? DictationTranslator.Failure == .needsDownload
                    ? MeetingLanguage.ui(zh: "\(target.uiName)還沒下載，已輸入原文", en: "\(target.uiName) isn't downloaded, typed the original text")
                    : MeetingLanguage.ui(zh: "翻譯失敗，已輸入原文", en: "Translation failed, typed the original text"), true)
            }
            #if DEBUG
            debugASR["translateMs"] = Self.ms(since: translateBegan)
            #endif
        }
        lastResult = result
        #if DEBUG
        let recordBegan = Date()
        #endif
        record(result, heard: raw, kind: .dictation)
        #if DEBUG
        debugASR["recordMs"] = Self.ms(since: recordBegan)
        debugMarkDelivered()
        #endif
        reset()
        if let resultSink {
            resultSink(result)
            return
        }
        #if DEBUG
        let insertBegan = Date()
        #endif
        let outcome = await TextInserter.insert(result)
        #if DEBUG
        debugASR["insertMs"] = Self.ms(since: insertBegan)
        #endif
        if outcome == .copiedOnly {
            show(MeetingLanguage.ui(zh: "已複製，按 ⌘V 貼上", en: "Copied. Press ⌘V to paste."), needsTrust: true)
        } else if let trouble {
            show(trouble.text, problem: trouble.problem)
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
        #if DEBUG
        debugMarkDelivered()
        #endif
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
        // 提早送出的台灣版辨識：出錯、取消、做完都在這裡收掉，上一次的結果不會漏到下一次
        taiwanTask?.cancel()
        taiwanTask = nil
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
         "hotKey": DictationHotKey.shared.current()?.display ?? NSNull(), "hotKeyRegistered": DictationHotKey.shared.isRegistered(),
         "hotKeyStatus": Int(DictationHotKey.shared.status()),
         "translateHotKey": DictationHotKey.shared.current(.translate)?.display ?? NSNull(),
         "translateHotKeyRegistered": DictationHotKey.shared.isRegistered(.translate),
         "translateLanguage": DictationSettings.translateLanguage?.rawValue ?? NSNull(), "outputTarget": outputTarget?.rawValue ?? NSNull(),
         "polish": DictationSettings.polish,
         "polishUnavailable": DictationPolisher.unavailableReason ?? NSNull(), "problemCount": problemCount,
         "polishEngine": DictationPolisher.engine?.rawValue ?? NSNull(), "outputLanguage": DictationSettings.outputLanguage?.rawValue ?? NSNull(),
         "editing": editTarget != nil, "taiwanModel": taiwanModelState]
    }

    private var taiwanModelState: [String: Any] {
        let model = TaiwanASRModel.shared
        var phase = "idle"
        switch model.phase {
        case .idle: break
        case .importing: phase = "importing"
        case .checking: phase = "checking"
        case .downloading(let fraction): phase = "downloading \(Int(fraction * 100))%"
        case .failed(let message): phase = "failed: " + message
        }
        return ["installed": model.info?.name ?? NSNull(), "id": model.info?.id ?? NSNull(), "bytes": model.info?.bytes ?? 0, "phase": phase,
                "upToDate": model.upToDate, "catalog": TaiwanASRModel.catalogURL != nil,
                "on": DictationSettings.taiwanModel, "active": TaiwanASRModel.activeDirectory?.path ?? NSNull()]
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
    private var recording: [Float] = []
    var onLevel: ((Float) -> Void)?
    /// 台灣版辨識要整段錄音（最多 5 分鐘，約 19 MB）
    var keepsRecording: Bool {
        get { lock.withLock { keeps } }
        set { lock.withLock { keeps = newValue } }
    }
    private var keeps = false

    /// 拿走這次錄下的聲音
    func takeRecording() -> [Float] {
        lock.withLock { let r = recording; recording = []; return r }
    }

    /// 看一下目前錄到的（不拿走）：陣列是寫入時才複製，之後沒有新的聲音就不花力氣
    func peekRecording() -> [Float] {
        lock.withLock { recording }
    }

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
        recording = []
        keeps = false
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
        if keeps, recording.count < 16_000 * 300 { recording += samples }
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
