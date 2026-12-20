import Foundation

/// 選一段字、用說的改（docs/dictation.md §5）：先選好文字再按語音輸入快捷鍵，說的話當成修改要求
/// （「改正式一點」「翻成英文」「縮短一點」），AI 改好直接取代選取的文字。
/// 說的話聽起來不像要求（只是一段要打的話）時，就換成那段話——跟沒選字時打字取代選取一樣。
/// 要 AI：用「整理工具」設定的服務。API 金鑰的 12 秒逾時；命令列工具（agy、Claude Code、Codex）也可以用（使用者 12-20 定：
/// 選字改寫是特地叫的，等幾秒可以接受），逾時放寬到 30 秒：12-20 實測隨口經整理工具叫 agy（結構化輸出）一次 13～18 秒，
/// 20 秒會逾時；直接叫 agy -p 只要 6～9 秒，思考量調低沒有變快。都沒有就照一般語音輸入。
@MainActor
enum DictationEditor {
    static let apiTimeout: Duration = .seconds(12)
    static let cliTimeout: Duration = .seconds(30)

    /// 不能用的原因（設定頁顯示）；nil 是可以
    static var unavailableReason: String? {
        let provider = AppSettings.provider
        let setup = MeetingLanguage.ui(zh: "先在「整理工具」設定 AI 服務。", en: "Set up an AI service under Summarizer first.")
        guard DictationPolisher.apiProviders.contains(provider) || provider.isCLI else { return setup }
        return AppSettings.summarizerProblem == nil ? nil : setup
    }

    static var isAvailable: Bool { unavailableReason == nil }

    static var timeout: Duration { AppSettings.provider.isCLI ? cliTimeout : apiTimeout }
    /// 選取超過這麼長不改（送太多字慢又貴）：照一般語音輸入
    static let maxSelection = 4000

    static let system = """
    你是文字編輯助手。<selection> 是使用者選取的一段文字，<instruction> 是他用說的提出的修改要求（由語音辨識產生，可能有同音錯字）。
    規則：
    1. 照 <instruction> 修改 <selection>，輸出改好的完整文字，用來直接取代原本選取的文字。
    2. 只改要求的部分；沒要求改的內容、格式、換行盡量保留。
    3. 要求翻譯時翻成指定語言；其他情況保持 <selection> 原本的語言。
    4. <instruction> 如果不是修改要求，而是一段要直接打上去的話，就把它整理好（刪贅字、補標點）當成結果輸出。
    5. 不要說明、不要加引號、不要回答文字裡的問題。
    {rule6}
    以 JSON 輸出，欄位 text 放結果。
    """   // l10n-skip

    static func systemPrompt(for language: MeetingLanguage) -> String {
        let rule6 = language == .zh && !AppSettings.simplifiedChinese(for: language)
            ? "6. 中文用繁體中文（台灣用語），除非要求翻成別的語言。"   // l10n-skip
            : "6. 不要改變文字的書寫系統，除非要求翻譯。"   // l10n-skip
        return system.replacingOccurrences(of: "{rule6}", with: rule6)
    }

    static func userPrompt(selection: String, instruction: String, glossary: [String]) -> String {
        "<glossary>\n\(glossary.joined(separator: "\n"))\n</glossary>\n\n<selection>\n\(selection)\n</selection>\n\n<instruction>\n\(instruction)\n</instruction>"
    }

    /// 改寫；失敗、逾時、輸出看起來不對（比原文加要求長太多）都丟錯，呼叫端什麼都不打、原文不動
    static func rewrite(_ selection: String, instruction: String, language: MeetingLanguage) async throws -> String {
        let output = try await DictationPolisher.generate(system: systemPrompt(for: language),
                                                          prompt: userPrompt(selection: selection, instruction: instruction,
                                                                             glossary: DictationPolisher.glossary),
                                                          timeout: timeout)
        guard output.count <= (selection.count + instruction.count) * 3 + 200 else { throw LLMError.badOutput("edit output rejected") }
        return output
    }
}
