import XCTest
@testable import Shiyin

/// 在這台 Mac 上潤飾、翻譯（docs/dictation.md §5）：流程用假的模型測；真的模型看 SpokenPolishBenchTests
@MainActor
final class LocalPolisherTests: ShiyinTestCase {
    /// 假的模型：照順序回答，記下每次收到的字與提示詞
    private actor Fake {
        struct Boom: Error {}
        var replies: [String?]
        var delay: Double
        private(set) var calls: [(text: String, instructions: String)] = []

        init(_ replies: [String?], delay: Double = 0) { self.replies = replies; self.delay = delay }

        func answer(_ text: String, _ instructions: String) async throws -> String {
            calls.append((text, instructions))
            if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
            guard !replies.isEmpty, let reply = replies.removeFirst() else { throw Boom() }
            return reply
        }
    }

    private func polish(_ text: String, _ fake: Fake, timeout: TimeInterval = 5) async -> LocalPolisher.Result {
        await LocalPolisher.polish(text, timeout: timeout) { try await fake.answer($0, $1) }
    }

    func testPolishesAndKeepsSpacing() async {
        let fake = Fake(["明天下午3點我們先開會。"])
        let r = await polish("嗯就是明天下午 3點我們先開會這樣子", fake)
        XCTAssertEqual(r, .init(text: "明天下午 3點我們先開會。", problem: nil))
    }

    /// 太短、太長都不叫模型
    func testShortAndLongSkipModel() async {
        let fake = Fake([])
        let short = await polish("好那明天見", fake)
        XCTAssertEqual(short, .init(text: "好那明天見", problem: nil))
        let long = await polish(String(repeating: "今天天氣很好，", count: 200), fake)
        XCTAssertEqual(long.problem, .tooLong)
        let calls = await fake.calls.count
        XCTAssertEqual(calls, 0)
    }

    /// 沒過把關：把原因告訴模型再試一次；第二次還是不行就打固定規則整理過的字
    func testRetryThenFallsBack() async {
        let good = Fake(["明天下午 2 點匯 1500 元。", "明天下午 3點匯 1500 元。"])
        let retried = await polish("明天下午 3點匯 1500 元", good)
        XCTAssertEqual(retried, .init(text: "明天下午 3點匯 1500 元。", problem: nil))
        let calls = await good.calls
        XCTAssertEqual(calls.count, 2)
        XCTAssertTrue(calls[1].instructions.contains("上一次的結果不能用"))

        // 回答了問題：兩次都擋下，打出去的還是說的話
        let answering = Fake(["台灣最高的山是玉山。", "是玉山。"])
        let kept = await polish("嗯台灣最高的山是哪一座你知道嗎", answering)
        XCTAssertEqual(kept, .init(text: "台灣最高的山是哪一座你知道嗎？", problem: .rejected))
    }

    /// 「明天下午」整理成「明天」：少了時段，要重做；改口說錯的那個時段不算少
    func testKeepsDayAndPartOfDay() async {
        let fake = Fake(["明天我們先開會。", "明天下午我們先開會。"])
        let r = await polish("嗯就是明天下午我們先開會這樣子", fake)
        XCTAssertEqual(r, .init(text: "明天下午我們先開會。", problem: nil))
        let reason = await fake.calls[1].instructions
        XCTAssertTrue(reason.contains("「下午」"))
        let corrected = await polish("我們明天上午，不對，下午去看場地", Fake(["我們明天下午去看場地。"]))
        XCTAssertEqual(corrected, .init(text: "我們明天下午去看場地。", problem: nil))
    }

    /// 隨口辨識出來的改口常黏在一起（12-25 合成語音的實際結果）：規則要認得出來，不用靠模型
    func testCorrectionsAsRecognized() {
        let cases = [("幫我訂明天晚上7點不對，8點的位子四個人。", "幫我訂明天晚上8點的位子四個人。"),
                     ("這個月的電費是1200，喔，不是是1350元。", "這個月的電費是1350元。"),
                     ("報名費是500元不對是600元。", "報名費是600元。"),
                     ("我們約六點半喔不對七點半在門口等。", "我們約七點半在門口等。"),
                     ("總共12個啊不是，是15個。", "總共15個。"),
                     ("截止日是12月20號更正一下是12月22號。", "截止日是12月22號。"),
                     ("我們明天下午開會啊，不對是後天下午3點。", "我們後天下午3點開會啊。")]
        for (heard, want) in cases {
            XCTAssertEqual(SpokenCorrection.ruleFix(VoiceTextTidy.prepare(SpokenChecks.separateCorrections(heard))), want, heard)
        }
        // 不是改口的一個字都不動
        for s in ["我有兩個不是三個，你不要搞錯了。", "這件事不是我不想做，是真的沒有時間。", "這不是是非題。", "你是不是是學生", "這樣不對，要重做",
                  "會議改到禮拜四，抱歉，我講錯了，是禮拜五下午2點。", "對不對是一回事"] {
            XCTAssertEqual(SpokenChecks.separateCorrections(s), s, s)
        }
    }

    /// 有改口但模型沒改好（意思會反過來）：不採用，打說的話
    func testUnappliedCorrectionRejected() async {
        let said = "我們約在台北車站，不是，是市政府站的二號出口。"
        let wrong = "我們約在台北車站，不是市政府站的二號出口。"
        let r = await polish(said, Fake([wrong, wrong, wrong]))
        XCTAssertEqual(r, .init(text: said, problem: .rejected))
        let right = "我們約在市政府站的二號出口。"
        let ok = await polish(said, Fake([right, right]))
        XCTAssertEqual(ok, .init(text: right, problem: nil))
    }

    func testAddedParticlesDropped() {
        XCTAssertEqual(SpokenChecks.dropAddedParticles("真的沒有時間啦。", original: "是真的沒有時間"), "真的沒有時間。")
        XCTAssertEqual(SpokenChecks.dropAddedParticles("好啦，我知道了喔。", original: "好啦我知道了"), "好啦，我知道了。")
        XCTAssertEqual(SpokenChecks.dropAddedParticles("我們走吧！", original: "我們走吧"), "我們走吧！")
        XCTAssertEqual(SpokenChecks.dropAddedParticles("去酒吧喝一杯", original: "去酒吧喝一杯"), "去酒吧喝一杯")
    }

    /// 模型壞掉、太慢：都有字可以打，而且準時
    func testErrorAndTimeout() async {
        let broken = await polish("那個，我們明天早上先去看場地", Fake([nil]))
        XCTAssertEqual(broken, .init(text: "我們明天早上先去看場地", problem: .failed))
        let began = Date()
        let slow = await polish("我們明天早上先去看場地", Fake(["我們明天早上先去看場地。"], delay: 5), timeout: 0.3)
        XCTAssertEqual(slow, .init(text: "我們明天早上先去看場地", problem: .timeout))
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
    }

    /// 改口：規則能確定的先改好才交給模型；模型沒做成也打改好的
    func testCorrectionFixedByRuleFirst() async {
        let fake = Fake(["幫我訂明天晚上八點的位子。"])
        let r = await polish("幫我訂明天晚上七點，不對，八點的位子", fake)
        XCTAssertEqual(r, .init(text: "幫我訂明天晚上八點的位子。", problem: nil))
        let sent = await fake.calls.map(\.text)
        XCTAssertEqual(sent, ["幫我訂明天晚上八點的位子"])
        let failed = await polish("幫我訂明天晚上七點，不對，八點的位子", Fake([nil]))
        XCTAssertEqual(failed, .init(text: "幫我訂明天晚上八點的位子", problem: .failed))
    }

    /// 詞彙表、JSON 都不能進提示詞（12-25 實測會把詞彙表的字混進輸出）
    func testPromptStaysPlain() {
        XCTAssertFalse(AITextRules.spokenSystemPrompt.contains("glossary"))
        XCTAssertFalse(AITextRules.spokenSystemPrompt.contains("JSON"))
        XCTAssertTrue(AITextRules.spokenSystemPrompt.hasPrefix("你是文字整理助手"))
        XCTAssertTrue(AITextRules.spokenSystemPrompt.hasSuffix("只做本任務。"))
        XCTAssertEqual(AITextRules.userMessage("字"), "<text>\n字\n</text>")
    }

    func testEnginePick() {
        XCTAssertEqual(DictationPolisher.pick(api: false, local: true, stored: nil), .local)
        XCTAssertEqual(DictationPolisher.pick(api: false, local: true, stored: .api), .local)
        XCTAssertEqual(DictationPolisher.pick(api: true, local: false, stored: .local), .api)
        // 兩種都能用：照選的；沒選過用原本就設定好的 API
        XCTAssertEqual(DictationPolisher.pick(api: true, local: true, stored: nil), .api)
        XCTAssertEqual(DictationPolisher.pick(api: true, local: true, stored: .local), .local)
        XCTAssertNil(DictationPolisher.pick(api: false, local: false, stored: .local))
    }

    func testTranslationChoices() {
        let zh = AITranslateTarget.choices(for: .zh)
        XCTAssertFalse(zh.contains(.chinese))
        XCTAssertEqual(zh.count, 12)
        let en = AITranslateTarget.choices(for: .en)
        XCTAssertTrue(en.contains(.chinese))
        XCTAssertFalse(en.contains(.english))
        XCTAssertNil(DictationTranslator.pair(from: .zh, to: .chinese))
    }

    /// 說的跟要打的是同一種語言：原樣，不叫翻譯
    func testSameLanguageUntouched() async throws {
        let out = try await DictationTranslator.translate("今天先這樣", from: .zh, to: .chinese)
        XCTAssertEqual(out, "今天先這樣")
    }
}
