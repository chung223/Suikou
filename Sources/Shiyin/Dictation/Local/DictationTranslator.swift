import Foundation
import Translation

/// 說中文、打出別的語言（docs/dictation.md §5）：講完（潤飾過）再用 macOS 內建的翻譯翻好才打出去。
/// 在這台 Mac 上翻，不連網；語言要先下載（設定頁選的時候由系統詢問）。翻不成就照說的話打，不會什麼都沒有
@MainActor
enum DictationTranslator {
    static let timeout: TimeInterval = 6
    /// 一次最多翻多少字，超過就照說的話打
    static let maxChars = 1000

    enum Status: Equatable {
        /// 說的就是這種語言，不用翻
        case notNeeded
        case ready, needsDownload, unsupported
    }

    enum Failure: Error { case needsDownload, unsupported, tooLong, timeout, rejected }

    /// 從說的語言翻成 target 的語言對；同一種語言、系統不支援（粵語）回 nil
    static func pair(from language: MeetingLanguage, to target: AITranslateTarget) -> (source: Locale.Language, target: Locale.Language)? {
        guard var code = language.profile.translation else { return nil }
        if AppSettings.simplifiedChinese(for: language) { code = "zh-Hans" }
        let source = Locale.Language(identifier: code), to = Locale.Language(identifier: target.appleLanguage)
        return source.languageCode == to.languageCode ? nil : (source, to)
    }

    static func status(from language: MeetingLanguage, to target: AITranslateTarget) async -> Status {
        guard let pair = pair(from: language, to: target) else {
            return language.profile.translation == nil ? .unsupported : .notNeeded
        }
        switch await LanguageAvailability().status(from: pair.source, to: pair.target) {
        case .installed: return .ready
        case .supported: return .needsDownload
        default: return .unsupported
        }
    }

    /// 翻好的字；說的就是這種語言時原樣回傳
    static func translate(_ text: String, from language: MeetingLanguage, to target: AITranslateTarget) async throws -> String {
        switch await status(from: language, to: target) {
        case .notNeeded: return text
        case .needsDownload: throw Failure.needsDownload
        case .unsupported: throw Failure.unsupported
        case .ready: break
        }
        guard text.count <= maxChars else { throw Failure.tooLong }
        guard let pair = pair(from: language, to: target) else { return text }
        let result: Result<String, any Error>? = await Deadline.run(timeout) {
            do {
                return .success(try await TranslationSession(installedSource: pair.source, target: pair.target).translate(text).targetText)
            } catch {
                return .failure(error)
            }
        }
        guard let result else { throw Failure.timeout }
        // Apple 翻譯給的是純譯文，不清洗（cleaned: false）：清洗會把「我無法幫你」這種正常的譯文當成拒答
        guard let ok = AITextGuard.acceptTranslation(try result.get(), target: target, original: text, cleaned: false) else { throw Failure.rejected }
        return target == .chinese ? AppSettings.script(ok, for: .zh) : ok
    }
}

extension AITranslateTarget {
    /// 選單上的名字
    var uiName: String {
        switch self {
        case .chinese: MeetingLanguage.ui(zh: "中文", en: "Chinese")
        case .english: MeetingLanguage.ui(zh: "英文", en: "English")
        case .japanese: MeetingLanguage.ui(zh: "日文", en: "Japanese")
        case .korean: MeetingLanguage.ui(zh: "韓文", en: "Korean")
        case .spanish: MeetingLanguage.ui(zh: "西班牙文", en: "Spanish")
        case .french: MeetingLanguage.ui(zh: "法文", en: "French")
        case .german: MeetingLanguage.ui(zh: "德文", en: "German")
        case .vietnamese: MeetingLanguage.ui(zh: "越南文", en: "Vietnamese")
        case .thai: MeetingLanguage.ui(zh: "泰文", en: "Thai")
        case .indonesian: MeetingLanguage.ui(zh: "印尼文", en: "Indonesian")
        case .italian: MeetingLanguage.ui(zh: "義大利文", en: "Italian")
        case .portuguese: MeetingLanguage.ui(zh: "葡萄牙文（巴西）", en: "Portuguese (Brazil)")
        case .russian: MeetingLanguage.ui(zh: "俄文", en: "Russian")
        }
    }

    /// 選單列出的：跟說的語言不同的都列
    @MainActor static func choices(for language: MeetingLanguage) -> [AITranslateTarget] {
        allCases.filter { DictationTranslator.pair(from: language, to: $0) != nil }
    }
}
