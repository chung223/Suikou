import AppKit
import FoundationModels

/// 在這台 Mac 上潤飾語音輸入（docs/dictation.md §5）：用 macOS 內建的 Apple 智慧，不連網、不用 API 金鑰、不用下載模型。
/// 流程照貼貼的聽寫整理：固定規則（贅字、改口的逗號）→ 改口能用規則確定的先改好 → 模型整理 → 把關 → 不過就說明原因再試一次。
/// 還是不行就用固定規則整理過的字，絕不打出沒過把關的內容。
/// 詞彙表不給模型看：12-25 實測連同詞彙表送進去會把詞彙表的字混進輸出；專有名詞在這之前已經由 ChineseTermFix 修好
enum LocalPolisher {
    /// 整件事（含改口、重試）最多等多久
    static let timeout: TimeInterval = 6

    /// 沒有用模型整理好的原因（不帶內容）
    enum Problem: String { case tooLong, rejected, timeout, failed }

    struct Result: Equatable {
        /// 可以直接打出去的字：整理好的，或固定規則整理過的
        var text: String
        /// nil＝整理好了，或太短、本來就不用叫模型
        var problem: Problem?
    }

    /// 叫一次模型：要整理的字、系統提示 → 輸出。測試換假的
    typealias Model = @Sendable (_ text: String, _ instructions: String) async throws -> String

    static func polish(_ text: String, timeout: TimeInterval = timeout, model: @escaping Model) async -> Result {
        let original = VoiceTextTidy.prepare(SpokenChecks.separateCorrections(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        func done(_ s: String, _ problem: Problem? = nil) -> Result { Result(text: VoiceTextTidy.questionMark(s), problem: problem) }
        guard original.count >= AITextRules.minSpokenChars else { return done(original) }
        guard original.count <= AITextRules.maxSpokenChars else { return done(original, .tooLong) }

        let clock = ContinuousClock()
        let started = clock.now
        func remaining() -> TimeInterval { timeout - started.duration(to: clock.now) / .seconds(1) }

        // 有改口（「七點，不對，八點」）：先只做改口。跟刪贅字、補標點擠在同一次，模型常刪了「不對」卻留著說錯的那個（貼貼 12-19 實考）
        var source = original
        if SpokenCorrection.retractedEnd(original) != nil {
            if let fixed = SpokenCorrection.ruleFix(original) {
                source = fixed
            } else if case .success(let raw)? = await run(original, SpokenCorrection.prompt, seconds: min(timeout / 2, 4), model),
                      let ok = SpokenCorrection.accept(raw, original: original) {
                source = ok
            }
        }

        var instructions = AITextRules.spokenSystemPrompt
        for attempt in 0..<2 {
            guard remaining() > 0.2 else { return done(source, .timeout) }
            switch await run(source, instructions, seconds: remaining(), model) {
            case nil: return done(source, .timeout)
            case .failure?: return done(source, .failed)
            case .success(let raw)?:
                // 把關一律跟原文比（不是跟改口改過的比）；改口、日子、時段另外跟送進去的比
                switch AITextGuard.checkRewrite(raw, original: original, style: .spoken).flatMap({ SpokenChecks.check($0, source: source) }) {
                case .success(let ok): return done(SpokenChecks.dropAddedParticles(VoiceTextTidy.restoreSpacing(ok, original: original), original: original))
                case .failure(let problem):
                    if attempt == 1 { return done(source, .rejected) }
                    instructions = AITextRules.retryPrompt(problem: problem)
                }
            }
        }
        return done(source, .rejected)
    }

    private static func run(_ text: String, _ instructions: String, seconds: TimeInterval, _ model: @escaping Model) async -> Swift.Result<String, any Error>? {
        await Deadline.run(seconds) {
            do { return .success(try await model(text, instructions)) } catch { return .failure(error) }
        }
    }
}

/// 限時：到時間就回 nil 並取消還在跑的那一件，不等它真的停下來
enum Deadline {
    static func run<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async -> T) async -> T? {
        let once = Once<T>()
        let task = Task { once.resume(await work()) }
        let timer = Task {
            try? await Task.sleep(for: .seconds(max(0, seconds)))
            once.resume(nil)
        }
        let result = await withCheckedContinuation { once.wait($0) }
        task.cancel()
        timer.cancel()
        return result
    }

    /// 兩邊誰先到就用誰的，只回一次
    private final class Once<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T?, Never>?
        private var early: T??
        private var finished = false

        func wait(_ c: CheckedContinuation<T?, Never>) {
            lock.lock()
            if let early {
                lock.unlock()
                c.resume(returning: early)
            } else {
                continuation = c
                lock.unlock()
            }
        }

        func resume(_ value: T?) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            let c = continuation
            continuation = nil
            if c == nil { early = .some(value) }
            lock.unlock()
            c?.resume(returning: value)
        }
    }
}

/// macOS 內建的 Apple 智慧（Foundation Models）
@MainActor
enum AppleModel {
    enum Status: Equatable {
        case ready
        /// 系統設定裡的 Apple 智慧沒打開
        case off
        /// 打開了，系統還在下載模型
        case preparing
        /// 這台 Mac 沒有
        case unsupported
    }

    /// 改寫的是使用者自己說的話：用寬鬆的護欄，不要被一般聊天的安全機制擋太多
    private static let model = SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations)
    /// 按下快捷鍵時先備好的一次（講完馬上能用，不用等模型載入）；用過就丟，不留對話
    private static var warm: LanguageModelSession?

    static var status: Status {
        switch model.availability {
        case .available: .ready
        case .unavailable(.appleIntelligenceNotEnabled): .off
        case .unavailable(.modelNotReady): .preparing
        case .unavailable: .unsupported
        }
    }

    /// 系統設定的「Apple Intelligence 與 Siri」
    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") { NSWorkspace.shared.open(url) }
    }

    static func prewarm() {
        guard warm == nil, status == .ready else { return }
        let session = LanguageModelSession(model: model, instructions: AITextRules.spokenSystemPrompt)
        session.prewarm()
        warm = session
    }

    static func respond(_ text: String, instructions: String) async throws -> String {
        let session: LanguageModelSession
        if instructions == AITextRules.spokenSystemPrompt, let ready = warm {
            session = ready
            warm = nil
        } else {
            session = LanguageModelSession(model: model, instructions: instructions)
        }
        // 上限一定要給：12-25 實測模型偶爾停不下來，一句話跑了 189 秒
        let options = GenerationOptions(temperature: 0.2, maximumResponseTokens: text.count * 2 + 64)
        return try await session.respond(to: AITextRules.userMessage(text), options: options).content
    }
}
