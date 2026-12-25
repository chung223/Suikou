import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 設定 → 語音輸入（docs/dictation.md §8）
struct DictationSettingsView: View {
    @AppStorage(DictationSettings.enabledKey) private var enabled = false
    @AppStorage(DictationSettings.hotKeyKey) private var storedHotKey = DictationShortcut.default.stored
    @AppStorage(DictationSettings.polishKey) private var polish = true
    @AppStorage(DictationSettings.polishEngineKey) private var polishEngine = ""
    @AppStorage(DictationSettings.fixTermsKey) private var fixTerms = true
    @AppStorage(DictationSettings.voiceEditKey) private var voiceEdit = true
    @AppStorage(DictationSettings.appToneKey) private var appTone = true
    @AppStorage(DictationSettings.historyKey) private var keepHistory = true
    @AppStorage(DictationSettings.taiwanModelKey) private var taiwan = false
    private let taiwanModel = TaiwanASRModel.shared
    @Environment(\.openWindow) private var openWindow
    @State private var recording = false
    @State private var monitor: Any?
    @State private var trusted = TextInserter.isTrusted
    @State private var hotKeyFailed = false
    /// 錄快捷鍵時正按著的修飾鍵（按鈕上即時顯示「⌃⌥…」）
    @State private var held = HeldModifiers()
    /// 錄快捷鍵時按的鍵不能用：說明為什麼（原本默默忽略，看起來像沒反應）
    @State private var recordHint: String?

    private var shortcut: DictationShortcut? { storedHotKey.isEmpty ? nil : DictationShortcut(stored: storedHotKey) ?? .default }
    private var polishReason: String? { DictationPolisher.unavailableReason }
    /// 目前用哪一種潤飾（兩種都能用時照選的）
    private var engine: DictationPolisher.Engine? {
        DictationPolisher.canChooseEngine ? DictationPolisher.pick(api: true, local: true, stored: .init(rawValue: polishEngine)) : DictationPolisher.engine
    }
    private var editReason: String? { DictationEditor.unavailableReason }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $enabled) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(MeetingLanguage.ui(zh: "語音輸入", en: "Dictation"))
                        Text(MeetingLanguage.ui(zh: "在任何 App 按快捷鍵說話，字會打在游標的位置。",
                                                en: "Press the shortcut in any app and speak; the text is typed where your cursor is."))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .onChange(of: enabled) { _, _ in refreshHotKeyStatus() }
            }

            Section {
                LabeledContent(MeetingLanguage.ui(zh: "快捷鍵", en: "Shortcut")) {
                    HStack(spacing: 8) {
                        Button(recording ? (held.now.isEmpty ? MeetingLanguage.ui(zh: "請按下新的快捷鍵…", en: "Press the new shortcut…") : held.now + "…")
                                         : (shortcut?.display ?? MeetingLanguage.ui(zh: "未設定", en: "Not set"))) {
                            recording ? stopRecording() : startRecording()
                        }
                        .font(.system(.body, design: .rounded).weight(.medium))
                        .frame(minWidth: 120)
                        if shortcut != nil, !recording {
                            Button(MeetingLanguage.ui(zh: "清除", en: "Clear")) { storedHotKey = ""; refreshHotKeyStatus() }
                                .buttonStyle(.link)
                        }
                        if storedHotKey != DictationShortcut.default.stored, !recording {
                            Button(MeetingLanguage.ui(zh: "恢復預設", en: "Reset")) { storedHotKey = DictationShortcut.default.stored; refreshHotKeyStatus() }
                                .buttonStyle(.link)
                        }
                    }
                }
                Text(MeetingLanguage.ui(zh: "按住說話、放開結束；點一下則持續聽，再按一下結束。聽的時候按 Esc 取消。",
                                        en: "Hold to talk and release to finish. Tap once to keep listening, and tap again to finish. Press Esc to cancel."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if recording {
                    Text(recordHint ?? MeetingLanguage.ui(zh: "只按右邊的 ⌥ 或 ⌘，或按住 ⌃、⌥、⌘ 再加一個鍵，例如 ⌥D。按 Esc 取消。",
                                                          en: "Press the right ⌥ or ⌘ alone, or hold ⌃, ⌥ or ⌘ and press another key, for example ⌥D. Press Esc to cancel."))
                        .font(.caption).foregroundStyle(recordHint == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(SuikouPalette.ember))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let solo = shortcut?.solo, !trusted, !recording {
                    Text(MeetingLanguage.ui(zh: "只按 \(solo.display) 要先允許「輔助使用」才有作用，按這頁最下面的「允許」。",
                                            en: "Using \(solo.display) alone needs Accessibility access. Click Allow at the bottom of this page."))
                        .font(.caption).foregroundStyle(SuikouPalette.ember).fixedSize(horizontal: false, vertical: true)
                }
                if hotKeyFailed {
                    Text(MeetingLanguage.ui(zh: "這組快捷鍵沒辦法註冊，可能已經被其他 App 使用，換一組試試。",
                                            en: "This shortcut couldn't be registered. Another app may be using it; try a different one."))
                        .font(.caption).foregroundStyle(SuikouPalette.ember)
                }
            }
            .disabled(!enabled)

            Section {
                Toggle(isOn: Binding(get: { taiwan && taiwanModel.info != nil }, set: { taiwan = $0 })) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(MeetingLanguage.ui(zh: "用台灣版辨識模型", en: "Use the Taiwan speech model"))
                        Text(MeetingLanguage.ui(zh: "台灣華語、中英夾雜比較準（例如 Slack、TestFlight 這類詞）。放開快捷鍵後才整段辨識，標點照系統辨識的放。開會的即時逐字稿也能用，開關在「轉錄」頁。",
                                                en: "More accurate for Taiwanese Mandarin mixed with English. The whole clip is recognized after you release the shortcut, with punctuation taken from the system recognizer. Live meeting transcripts can use it too; the switch is on the Transcription page."))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .disabled(taiwanModel.info == nil || !enabled)
                HStack(spacing: 8) {
                    let catalog = TaiwanASRModel.catalogURL != nil
                    switch taiwanModel.phase {
                    case .importing, .checking, .downloading:
                        if case .downloading(let fraction) = taiwanModel.phase {
                            ProgressView(value: fraction).frame(width: 80)
                            Text(MeetingLanguage.ui(zh: "下載台灣版模型 \(Int(fraction * 100))%", en: "Downloading the Taiwan model \(Int(fraction * 100))%"))
                                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                        } else {
                            ProgressView().controlSize(.small)
                            Text(taiwanModel.phase == .checking ? MeetingLanguage.ui(zh: "檢查有沒有新版…", en: "Checking for a new version…")
                                                                : MeetingLanguage.ui(zh: "核對、安裝模型中…", en: "Checking and installing the model…"))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                    default:
                        if let info = taiwanModel.info {
                            let size = ByteCountFormatter.string(fromByteCount: info.bytes, countStyle: .file)
                            Text(catalog && taiwanModel.upToDate
                                 ? MeetingLanguage.ui(zh: "「\(info.name)」，已是最新版", en: "\"\(info.name)\", up to date")
                                 : MeetingLanguage.ui(zh: "已裝「\(info.name)」，\(size)", en: "Installed \"\(info.name)\", \(size)"))
                                .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if catalog {
                                Button(MeetingLanguage.ui(zh: "檢查更新", en: "Check for Update")) { taiwanModel.checkForUpdate(manual: true) }
                            } else {
                                Button(MeetingLanguage.ui(zh: "換一份…", en: "Replace…")) { pickModel() }
                            }
                            Button(MeetingLanguage.ui(zh: "移除", en: "Remove")) { taiwanModel.remove() }
                        } else if catalog {
                            Text(MeetingLanguage.ui(zh: "要先下載模型（約 241 MB），之後有新版會自動更新。", en: "Download the model first (about 241 MB). New versions update automatically."))
                                .font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Button(MeetingLanguage.ui(zh: "下載", en: "Download")) { taiwanModel.checkForUpdate(manual: true) }
                        } else {
                            Text(MeetingLanguage.ui(zh: "要先匯入模型檔（tw-asr 做好的資料夾或 zip）。", en: "Import the model first (a folder or zip made by tw-asr)."))
                                .font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Button(MeetingLanguage.ui(zh: "匯入模型…", en: "Import Model…")) { pickModel() }
                        }
                    }
                }
                if case .failed(let message) = taiwanModel.phase {
                    Text(message).font(.caption).foregroundStyle(SuikouPalette.ember).fixedSize(horizontal: false, vertical: true)
                }
            }

            Section {
                if let polishReason {
                    // 不能用時不放灰掉的開關（點了沒反應，看不出要去哪裡設定），改成按鈕帶過去
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(MeetingLanguage.ui(zh: "AI 潤飾", en: "AI polish"))
                            Text(polishReason)
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        switch AppleModel.status {
                        case .off:
                            Button(MeetingLanguage.ui(zh: "打開系統設定", en: "Open System Settings")) { AppleModel.openSystemSettings() }
                        case .preparing: ProgressView().controlSize(.small)
                        case .ready, .unsupported:
                            Button(MeetingLanguage.ui(zh: "設定整理工具", en: "Set Up Summarizer")) { openWindow.settings(.provider) }
                        }
                    }
                } else {
                    Toggle(isOn: $polish) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(MeetingLanguage.ui(zh: "AI 潤飾", en: "AI polish"))
                            Text(polishDetail)
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if DictationPolisher.canChooseEngine {
                        Picker(MeetingLanguage.ui(zh: "潤飾用", en: "Polish with"),
                               selection: Binding(get: { engine ?? .api }, set: { polishEngine = $0.rawValue })) {
                            Text(MeetingLanguage.ui(zh: "這台電腦（不用上網）", en: "This Mac (no internet)")).tag(DictationPolisher.Engine.local)
                            Text(MeetingLanguage.ui(zh: "「整理工具」的 AI 服務", en: "Your Summarizer service")).tag(DictationPolisher.Engine.api)
                        }
                        .disabled(!polish)
                    }
                }
                Toggle(isOn: Binding(get: { voiceEdit && editReason == nil }, set: { voiceEdit = $0 })) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(MeetingLanguage.ui(zh: "選一段字，用說的改", en: "Edit selected text by voice"))
                        Text(editReason ?? MeetingLanguage.ui(zh: "先選好文字再按快捷鍵，說「改正式一點」「翻成英文」「縮短一點」，改好直接取代。用「整理工具」設定的 AI 服務；命令列工具（例如 agy）也可以，但每次要等 15 秒左右。",
                                                en: "Select text, press the shortcut and say \"make it more formal\", \"translate to English\" or \"shorten it\". The result replaces the selection. Uses the AI service set under Summarizer; command-line tools such as agy work too but take about 15 seconds."))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .disabled(editReason != nil)
                Toggle(isOn: Binding(get: { appTone && engine == .api }, set: { appTone = $0 })) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(MeetingLanguage.ui(zh: "看 App 調整語氣", en: "Match the tone to the app"))
                        Text(engine == nil ? MeetingLanguage.ui(zh: "要先能用上面的「AI 潤飾」。", en: "Needs AI polish above.")
                             : engine == .local ? MeetingLanguage.ui(zh: "在這台電腦上潤飾時不調語氣，要在「整理工具」用自己的 API 金鑰才有。",
                                                                     en: "Not available when polishing on this Mac. Needs your own API key under Summarizer.")
                             : MeetingLanguage.ui(zh: "潤飾時，在 LINE、Slack 這類聊天 App 保持口語，在郵件寫得正式，在文件用書面語，在終端機和寫程式的 App 保留原樣。",
                                                en: "When polishing, keeps chat apps like LINE and Slack casual, makes email formal, uses written style in documents and leaves terminals and code editors as is."))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .disabled(engine != .api)
                Toggle(isOn: $fixTerms) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(MeetingLanguage.ui(zh: "照詞彙表修正專有名詞和英文詞", en: "Fix names and English words"))
                        Text(MeetingLanguage.ui(zh: "聽成同音字的詞照「詞彙」頁改回來（例如四件會改成四健會），英文詞改回常見寫法（comit 改成 commit、line 改成 LINE）。在這台電腦上做，不用 AI。",
                                                en: "Fixes words misheard as sound-alikes using your Glossary, and corrects English words (comit → commit, line → LINE). Runs on this Mac, no AI needed."))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .disabled(!enabled)

            DictationTranslationSection()
                .disabled(!enabled)

            Section {
                Toggle(isOn: $keepHistory) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(MeetingLanguage.ui(zh: "留語音輸入紀錄", en: "Keep dictation history"))
                        Text(MeetingLanguage.ui(zh: "打出去的字留 \(DictationHistory.keepDays) 天，可以搜尋、再複製。只存在這台電腦。",
                                                en: "Keeps what you dictated for \(DictationHistory.keepDays) days so you can search and copy it again. Stored on this Mac only."))
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Button(MeetingLanguage.ui(zh: "打開紀錄", en: "Open History")) {
                    openWindow(id: DictationHistoryView.windowID)
                }
            }
            .disabled(!enabled)

            Section {
                if trusted {
                    Label(MeetingLanguage.ui(zh: "已允許輔助使用，可以直接打字", en: "Accessibility allowed, text is typed directly"),
                          systemImage: "checkmark.circle.fill")
                        .foregroundStyle(SuikouPalette.sage)
                } else {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(MeetingLanguage.ui(zh: "需要「輔助使用」權限才能直接打字", en: "Accessibility access is needed to type for you"))
                            Text(MeetingLanguage.ui(zh: "沒有的話，結果會放在剪貼簿，要自己按 ⌘V 貼上。",
                                                    en: "Without it, the text is put on the clipboard and you press ⌘V yourself."))
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Button(MeetingLanguage.ui(zh: "允許", en: "Allow")) { TextInserter.requestTrust() }
                    }
                }
            }
            .disabled(!enabled)
        }
        .formStyle(.grouped)
        .modifier(AccessibilityTrustWatch(trusted: $trusted))
        .onAppear { refreshHotKeyStatus() }
        .onDisappear { stopRecording() }
        // 錄到一半切去別的 App：要停下來，不然原本的快捷鍵一直是放掉的，按了沒反應
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in stopRecording() }
    }

    private var polishDetail: String {
        guard engine == .local else {
            return MeetingLanguage.ui(zh: "刪贅字、補標點、照詞彙表修正專有名詞。用「整理工具」設定的 AI 服務，6 秒內沒好就直接打原文。",
                                      en: "Removes filler words, adds punctuation and fixes names using your glossary. Uses the AI service set under Summarizer; types the original if it takes over 6 seconds.")
        }
        if AppSettings.defaultMeetingLanguage != .zh {
            return MeetingLanguage.ui(zh: "在這台電腦上潤飾目前只支援中文。", en: "Polishing on this Mac currently supports Chinese only.")
        }
        return MeetingLanguage.ui(zh: "刪贅字、補標點，說錯改口時只留後面的。在這台電腦上做，不用上網，也不用 API 金鑰。",
                                  en: "Removes filler words, adds punctuation and keeps only your correction when you misspeak. Runs on this Mac: no internet, no API key.")
    }

    /// 選模型的 zip 或資料夾
    private func pickModel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip, .folder]
        panel.message = MeetingLanguage.ui(zh: "選台灣版模型的 zip 或資料夾", en: "Choose the Taiwan model's zip or folder")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        taiwanModel.importModel(from: url)
    }

    /// 錄新的快捷鍵：先放掉目前的（不然按下去會直接開始聽），按 Esc 取消。
    /// 不能用的按法（單獨一個鍵、只按修飾鍵、被系統或別的 App 先收走）都要說明，不能沒反應
    private func startRecording() {
        recording = true
        recordHint = nil
        held = HeldModifiers()
        DictationHotKey.shared.register(nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            if event.type == .flagsChanged {
                switch held.change(to: DictationShortcut.heldLabel(event.modifierFlags), keyCode: UInt32(event.keyCode)) {
                case .solo(let key):
                    storedHotKey = DictationShortcut(solo: key).stored
                    stopRecording()
                case .unusable(let label): recordHint = DictationShortcut.modifierOnlyHint(label)
                case nil: break
                }
                return event
            }
            if event.keyCode == 53 {   // Esc
                stopRecording()
                return nil
            }
            held.key()
            guard let shortcut = DictationShortcut.from(event) else {
                recordHint = DictationShortcut.needsModifierHint(event)
                return nil
            }
            storedHotKey = shortcut.stored
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard recording else { return }
        recording = false
        recordHint = nil
        held = HeldModifiers()
        DictationController.shared.applySettings()
        refreshHotKeyStatus()
    }

    private func refreshHotKeyStatus() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            // 單獨的修飾鍵沒登記到只會是缺輔助使用權限，另外說明
            hotKeyFailed = DictationSettings.enabled && DictationSettings.shortcut != nil && DictationSettings.shortcut?.solo == nil
                && !DictationHotKey.shared.isRegistered
        }
    }
}

/// 輔助使用權限（設定的語音輸入頁、第一次打開的引導共用）：頁面開著時每 1.5 秒查一次（跟原本一樣，允許、取消畫面都自己跟上），
/// 回到前景時也查一次。值有變才寫回，不讓畫面每 1.5 秒白白重算；計時跟著畫面走，畫面重建不會重訂
struct AccessibilityTrustWatch: ViewModifier {
    @Binding var trusted: Bool

    func body(content: Content) -> some View {
        content
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1.5), tolerance: .seconds(0.3))
                    guard !Task.isCancelled else { return }
                    refresh()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() {
        let now = TextInserter.isTrusted
        if now != trusted { trusted = now }
    }
}
