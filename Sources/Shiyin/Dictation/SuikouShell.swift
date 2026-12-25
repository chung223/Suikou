import SwiftUI

/// 隨口的外殼（docs/dictation.md §12）：第一次打開先問用途、選單列的語音輸入區

enum SuikouPurpose: String, CaseIterable {
    case type, meet, both
    static let key = "suikouPurpose"

    var title: String {
        switch self {
        case .type: MeetingLanguage.ui(zh: "打字", en: "Typing")
        case .meet: MeetingLanguage.ui(zh: "開會", en: "Meetings")
        case .both: MeetingLanguage.ui(zh: "兩個都要", en: "Both")
        }
    }

    var detail: String {
        switch self {
        case .type: MeetingLanguage.ui(zh: "在任何 App 按快捷鍵說話，字直接打在游標的位置。", en: "Press a shortcut in any app and speak; the words are typed where your cursor is.")
        case .meet: MeetingLanguage.ui(zh: "錄下會議，轉成逐字稿，整理成摘要、決議和待辦。", en: "Record meetings, get transcripts, and turn them into summaries, decisions and to-dos.")
        case .both: MeetingLanguage.ui(zh: "語音輸入和會議紀錄都打開。", en: "Turn on both dictation and meeting notes.")
        }
    }

    var symbol: String {
        switch self {
        case .type: "keyboard"
        case .meet: "waveform"
        case .both: "square.grid.2x2"
        }
    }

    var includesDictation: Bool { self != .meet }

    /// 選了就套用：要打字就打開語音輸入；之後在設定裡隨時能改
    func apply() {
        UserDefaults.standard.set(rawValue, forKey: Self.key)
        UserDefaults.standard.set(includesDictation, forKey: DictationSettings.enabledKey)
    }
}

/// 引導第一頁：想拿隨口做什麼？三張一樣大的卡片
struct SuikouPurposePage: View {
    @AppStorage(SuikouPurpose.key) private var stored = ""
    var onPick: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(MeetingLanguage.ui(zh: "先選一個，之後在設定裡隨時能改。", en: "Pick one. You can change it any time in Settings."))
                .foregroundStyle(.secondary)
            ForEach(Array(SuikouPurpose.allCases.enumerated()), id: \.element) { index, purpose in
                let selected = stored == purpose.rawValue
                Button {
                    purpose.apply()
                    onPick()
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: purpose.symbol)
                            .font(.title2)
                            .foregroundStyle(selected ? SuikouPalette.clay : SuikouPalette.inkSoft)
                            .frame(width: 34)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(purpose.title).font(.headline).foregroundStyle(SuikouPalette.ink)
                            Text(purpose.detail).font(.callout).foregroundStyle(SuikouPalette.inkSoft)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(SuikouPalette.clay) }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .contentShape(Rectangle())
                    .background(RoundedRectangle(cornerRadius: 12).fill(SuikouPalette.panel))
                    .overlay(RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(selected ? SuikouPalette.clay : SuikouPalette.hairline, lineWidth: selected ? 1.5 : 1))
                }
                // 動畫（SwiftUI-Motion，Vendor/SwiftUIMotion）：第一次出現依序浮上來、滑鼠移上去輕輕浮起、按下縮一點
                .buttonStyle(.pressable(scale: 0.985))
                .hoverLift()
                .staggeredAppear(index: index, delayPerItem: 0.07, distance: 14)
            }
        }
    }
}

/// 選單列最上面的「語音輸入」區（§12）：狀態、快捷鍵、複製上一次。語音輸入關著時只有一行「打開語音輸入」
struct DictationMenuSection: View {
    @AppStorage(DictationSettings.enabledKey) private var enabled = false
    @AppStorage(DictationSettings.hotKeyKey) private var storedHotKey = DictationShortcut.default.stored
    @AppStorage(DictationSettings.outputLanguageKey) private var outputLanguage = ""
    @AppStorage(DictationSettings.translateHotKeyKey) private var translateHotKey = ""
    @AppStorage(DictationSettings.translateLanguageKey) private var translateLanguage = ""   // 換語言時跟著重畫
    @Environment(\.openWindow) private var openWindow
    let controller = DictationController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(dotColor).frame(width: 8, height: 8)
                Text(MeetingLanguage.ui(zh: "語音輸入", en: "Dictation")).font(.headline)
                Spacer()
                if enabled, let shortcut = DictationSettings.shortcut { keyCap(shortcut) }
            }
            Text(statusText).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if enabled {
                if !translateHotKey.isEmpty, let shortcut = DictationSettings.translateShortcut, let target = DictationSettings.translateLanguage {
                    HStack {
                        Text(MeetingLanguage.ui(zh: "說完打成\(target.uiName)", en: "Speak, type \(target.uiName)")).font(.callout)
                        Spacer()
                        keyCap(shortcut)
                    }
                }
                // 常換的放這裡：說中文打英文，打完改回來
                Picker(MeetingLanguage.ui(zh: "打出", en: "Type in"), selection: $outputLanguage) { DictationOutputChoices() }
                    .pickerStyle(.menu)
                    .fixedSize()
                    .onChange(of: outputLanguage) { _, _ in
                        // 還沒下載的語言：帶去設定頁下載（那裡系統才跳得出詢問）
                        guard let target = DictationSettings.outputLanguage else { return }
                        Task {
                            if await DictationTranslator.status(from: AppSettings.defaultMeetingLanguage, to: target) == .needsDownload {
                                openWindow.settings(.dictation)
                                NSApp.activate()
                            }
                        }
                    }
                Button(MeetingLanguage.ui(zh: "複製上一次語音輸入", en: "Copy last dictation")) { controller.copyLast() }
                    .buttonStyle(.plain)
                    .disabled(controller.lastResult == nil)
                    .foregroundStyle(controller.lastResult == nil ? .tertiary : .primary)
                Button(MeetingLanguage.ui(zh: "語音輸入紀錄…", en: "Dictation History…")) {
                    openWindow(id: DictationHistoryView.windowID)
                    NSApp.activate()
                }
                .buttonStyle(.plain)
            } else {
                Button(MeetingLanguage.ui(zh: "打開語音輸入", en: "Turn on dictation")) { enabled = true }
                    .buttonStyle(.plain)
                    .foregroundStyle(SuikouPalette.clay)
            }
        }
    }

    private func keyCap(_ shortcut: DictationShortcut) -> some View {
        Text(shortcut.display)
            .font(.system(.callout, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 5).fill(SuikouPalette.hairline))
    }

    private var dotColor: Color {
        if !enabled { return Color.secondary.opacity(0.4) }
        return controller.phase == .idle ? SuikouPalette.sage : SuikouPalette.ember
    }

    private var statusText: String {
        guard enabled else { return MeetingLanguage.ui(zh: "目前關著。", en: "Currently off.") }
        switch controller.phase {
        case .listening: return MeetingLanguage.ui(zh: "聆聽中…", en: "Listening…")
        case .finishing, .polishing: return MeetingLanguage.ui(zh: "整理中…", en: "Tidying up…")
        case .idle:
            if AppModel.shared.recorder.isRecording {
                return MeetingLanguage.ui(zh: "錄音中，語音輸入先暫停。", en: "Paused while recording a meeting.")
            }
            return MeetingLanguage.ui(zh: "按住快捷鍵說話，放開就打字。", en: "Hold the shortcut and speak; release to type.")
        }
    }
}

// MARK: 視窗底色（docs/dictation.md §12）

/// 隨口的視窗底色改成米灰紙（深色是夜霧灰），不用系統的純白、純黑。只改 NSWindow 的底色，
/// 畫在上面的會議頁版面不動（原作者更新才合得進來）。拾音原版不套用
private final class SuikouPaperView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard Brand.isSuikou, let window else { return }
        window.backgroundColor = NSColor(SuikouPalette.paper)
    }
}

private struct SuikouPaperAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { SuikouPaperView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

extension View {
    func suikouPaper() -> some View { background(SuikouPaperAccessor().frame(width: 0, height: 0)) }

    /// 主視窗的工具列（右邊頂端那條）：系統預設淺色是純白、深色是一條灰，改成跟底色連成一片
    @ViewBuilder func suikouToolbarPaper() -> some View {
        if Brand.isSuikou {
            toolbarBackground(SuikouPalette.paper, for: .windowToolbar)
        } else {
            self
        }
    }

    /// 設定頁這類 Form：系統的灰白底改成底色（分組的白框照舊）
    @ViewBuilder func suikouFormPaper() -> some View {
        if Brand.isSuikou {
            scrollContentBackground(.hidden).background(SuikouPalette.paper)
        } else {
            self
        }
    }

    /// 側欄：系統的冷灰改成暖一點的紙色（淺色比內容深一階、深色比內容亮一階，跟系統的習慣一樣）
    @ViewBuilder func suikouSidebar() -> some View {
        if Brand.isSuikou {
            scrollContentBackground(.hidden).background(SuikouPalette.sidebar)
        } else {
            self
        }
    }
}
