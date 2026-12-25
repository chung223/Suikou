import SwiftUI
import Translation

/// 「打出來的語言」的選項：設定頁與選單列共用。存空字串是不翻譯
struct DictationOutputChoices: View {
    var body: some View {
        Text(MeetingLanguage.ui(zh: "照說的話，不翻譯", en: "As spoken, no translation")).tag("")
        Divider()
        ForEach(AITranslateTarget.choices(for: AppSettings.defaultMeetingLanguage), id: \.rawValue) { target in
            Text(target.uiName).tag(target.rawValue)
        }
    }
}

/// 設定 → 語音輸入：翻譯後再打（docs/dictation.md §5、§8）
struct DictationTranslationSection: View {
    @AppStorage(DictationSettings.outputLanguageKey) private var outputLanguage = ""
    @State private var status: DictationTranslator.Status?
    /// 有值時由系統跳出下載語言的詢問
    @State private var download: TranslationSession.Configuration?

    private var target: AITranslateTarget? { AITranslateTarget(rawValue: outputLanguage) }

    var body: some View {
        Section {
            Picker(selection: $outputLanguage) {
                DictationOutputChoices()
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(MeetingLanguage.ui(zh: "打出來的語言", en: "Language to type"))
                    Text(MeetingLanguage.ui(zh: "說中文，直接打出外語。用 Mac 內建的翻譯，在這台電腦上做，不用上網。選單列也能換。",
                                            en: "Speak your language and type another. Uses the translation built into macOS, on this Mac, with no internet needed. You can also switch it from the menu bar."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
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
        .task { await refresh() }
        .onChange(of: outputLanguage) { _, _ in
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
