import SwiftUI
import Translation

/// 「平常的快捷鍵打出」的選項：設定頁與選單列共用。存空字串是不翻譯
struct DictationOutputChoices: View {
    var body: some View {
        Text(MeetingLanguage.ui(zh: "照說的話，不翻譯", en: "As spoken, no translation")).tag("")
        Divider()
        DictationLanguageChoices()
    }
}

private struct DictationLanguageChoices: View {
    var body: some View {
        ForEach(AITranslateTarget.choices(for: AppSettings.defaultMeetingLanguage), id: \.rawValue) { target in
            Text(target.uiName).tag(target.rawValue)
        }
    }
}

/// 設定 → 語音輸入：說中文、打外語（docs/dictation.md §5、§8）
struct DictationTranslationSection: View {
    @Binding var recording: DictationKey?
    let trusted: Bool
    @AppStorage(DictationSettings.outputLanguageKey) private var outputLanguage = ""
    @AppStorage(DictationSettings.translateLanguageKey) private var translateLanguage = ""
    @AppStorage(DictationSettings.translateHotKeyKey) private var translateHotKey = ""

    var body: some View {
        Section {
            DictationShortcutRow(key: .translate, title: MeetingLanguage.ui(zh: "翻譯快捷鍵", en: "Translation shortcut"),
                                 note: MeetingLanguage.ui(zh: "按住這顆鍵說中文，放開就打出外語；平常的快捷鍵照樣打中文。用 Mac 內建的翻譯，不用上網。",
                                                          en: "Hold this key and speak; the translation is typed when you release. Your regular shortcut still types what you say. Uses the translation built into macOS, with no internet needed."),
                                 stored: $translateHotKey, recording: $recording, trusted: trusted)
            if !translateHotKey.isEmpty {
                DictationLanguagePicker(title: MeetingLanguage.ui(zh: "翻譯快捷鍵打出", en: "Translation shortcut types"), note: nil,
                                        selection: Binding(get: { DictationSettings.pickTranslateLanguage(translateLanguage, from: choices)?.rawValue ?? "" },
                                                           set: { translateLanguage = $0 })) { DictationLanguageChoices() }
            }
            DictationLanguagePicker(title: MeetingLanguage.ui(zh: "平常的快捷鍵打出", en: "Regular shortcut types"),
                                    note: MeetingLanguage.ui(zh: "想一直打外語時才改這裡，選單列也能換。", en: "Change this only if you always want to type another language. You can also switch it from the menu bar."),
                                    selection: $outputLanguage) { DictationOutputChoices() }
        }
    }

    private var choices: [AITranslateTarget] { AITranslateTarget.choices(for: AppSettings.defaultMeetingLanguage) }
}

/// 選語言的一列；選了還沒下載的，由系統詢問要不要下載
private struct DictationLanguagePicker<Choices: View>: View {
    let title: String
    let note: String?
    @Binding var selection: String
    @ViewBuilder let choices: Choices
    @State private var status: DictationTranslator.Status?
    /// 有值時由系統跳出下載語言的詢問
    @State private var download: TranslationSession.Configuration?

    private var target: AITranslateTarget? { AITranslateTarget(rawValue: selection) }

    var body: some View {
        Picker(selection: $selection) {
            choices
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                if let note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .task { await refresh() }
        .onChange(of: selection) { _, _ in
            download = nil
            Task {
                await refresh()
                if status == .needsDownload { startDownload() }   // 剛選的：直接問要不要下載
            }
        }
        .translationTask(download) { session in
            try? await session.prepareTranslation()   // 使用者按取消也會丟錯：看下面實際的狀態就好
            download = nil
            await refresh()
        }
        if let target, status == .needsDownload {
            HStack {
                Text(MeetingLanguage.ui(zh: "\(target.uiName)還沒下載，下載好之前會照說的話打。", en: "\(target.uiName) isn't downloaded yet. Until then, text is typed as spoken."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(MeetingLanguage.ui(zh: "下載", en: "Download")) { startDownload() }.disabled(download != nil)
            }
        } else if let target, status == .unsupported {
            Text(MeetingLanguage.ui(zh: "macOS 不能把你說的語言翻成\(target.uiName)。", en: "macOS can't translate your language to \(target.uiName)."))
                .font(.callout).foregroundStyle(SuikouPalette.ember)
        }
    }

    private func refresh() async {
        guard let target else { status = nil; return }
        let found = await DictationTranslator.status(from: AppSettings.defaultMeetingLanguage, to: target)
        if self.target == target { status = found }
    }

    private func startDownload() {
        guard let target, let pair = DictationTranslator.pair(from: AppSettings.defaultMeetingLanguage, to: target) else { return }
        download = TranslationSession.Configuration(source: pair.source, target: pair.target)
    }
}
