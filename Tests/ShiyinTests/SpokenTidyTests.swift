// 語音輸入的固定整理與整理把關（不叫模型）：VoiceTextTidy、SpokenCorrection、AITextGuard。
// 從貼貼 PasteeTypingTests（8f53fc5）的 SpokenTidyTests、AITextTests 搬來，規則檔更新時一起更新
import XCTest
@testable import Shiyin

final class SpokenTidyTests: XCTestCase {
    func testSpaceBeforePunctuationRemoved() {
        XCTAssertEqual(VoiceTextTidy.apply("人生如戲 ，全靠演技 。"), "人生如戲，全靠演技。")
        XCTAssertEqual(VoiceTextTidy.apply("下午 3點用 Figma 做"), "下午 3點用 Figma 做")
    }

    func testFillersStripped() {
        let cases = [("嗯嗯好那我晚點再打給你", "好那我晚點再打給你"),
                     ("那個，你覺得要不要先問客戶？", "你覺得要不要先問客戶？"),
                     ("那個 API 的部分我明天處理", "API 的部分我明天處理"),
                     ("我們可以先開個會，這樣子，對啊。", "我們可以先開個會。"),
                     ("我我覺得這個這個方案應該應該可以", "我覺得這個方案應該可以"),
                     ("呃這個問題其實其實很簡單", "這個問題其實很簡單")]
        for (input, want) in cases { XCTAssertEqual(VoiceTextTidy.stripFillers(input), want, input) }
        // 不是贅字的不動
        for s in ["謝謝你，我們休息休息再看看", "對啊，我也這樣覺得", "那個人是誰", "看看再說", "嗯。"] {
            XCTAssertEqual(VoiceTextTidy.stripFillers(s), s, s)
        }
    }

    func testFillerChainsAndNage() {
        XCTAssertEqual(VoiceTextTidy.stripFillers("就是那個我剛剛有跟他講"), "我剛剛有跟他講")
        XCTAssertEqual(VoiceTextTidy.stripFillers("我跟你說喔那個明天的活動取消了"), "我跟你說喔明天的活動取消了")
        for s in ["那個人是誰", "那個箱子放在門口", "然後我們再討論", "就是他"] { XCTAssertEqual(VoiceTextTidy.stripFillers(s), s, s) }
    }

    func testQuestionMark() {
        XCTAssertEqual(VoiceTextTidy.questionMark("你可以幫我整理一下嗎"), "你可以幫我整理一下嗎？")
        XCTAssertEqual(VoiceTextTidy.questionMark("這是你的嗎。"), "這是你的嗎？")
        XCTAssertEqual(VoiceTextTidy.questionMark("他去哪了呢啊"), "他去哪了呢啊？")
        for s in ["好", "我知道。", "已經問過了？", "我不知道他是誰"] { XCTAssertEqual(VoiceTextTidy.questionMark(s), s, s) }
    }

    func testSpacingRestored() {
        XCTAssertEqual(VoiceTextTidy.restoreSpacing("會議改到早上10點半，在3樓。", original: "會議改到早上 10點半，在 3樓"),
                       "會議改到早上 10點半，在 3樓。")
        XCTAssertEqual(VoiceTextTidy.restoreSpacing("早上10點", original: "早上10點"), "早上10點")
    }

    func testCorrectionDetected() {
        for s in ["幫我訂七點，不對，八點的位子", "交給小陳，我是說小林啦", "預算 20萬，等一下，應該是 15萬",
                  "會議改到禮拜四，抱歉我講錯了，是禮拜五", "寄給 Kevin，啊不對，寄給 Jason", "兩杯拿鐵，不要，改成一杯"] {
            XCTAssertNotNil(SpokenCorrection.retractedEnd(s), s)
        }
        for s in ["不是我不想去，是真的沒時間", "你等一下再打給我", "明天的會議，不要遲到", "我是說真的，很好吃", "是 4秒不是 40秒"] {
            XCTAssertNil(SpokenCorrection.retractedEnd(s), s)
        }
    }

    func testUnpunctuatedCorrectionGetsCommas() {
        XCTAssertEqual(SpokenCorrection.punctuate("明天的會改到下午三點不對四點"), "明天的會改到下午三點，不對，四點")
        XCTAssertEqual(SpokenCorrection.punctuate("這份資料寄給陳主任呃不是林主任"), "這份資料寄給陳主任，呃不是，林主任")
        XCTAssertEqual(SpokenCorrection.punctuate("講師費是兩千五我是說三千五"), "講師費是兩千五，我是說，三千五")
        // 不是改口的不動
        for s in ["三點那班區間車不對號所以我改搭四點的", "我是說過要幫忙", "我有兩個不是三個", "是 4秒不是 40秒不要搞錯了"] {
            XCTAssertEqual(SpokenCorrection.punctuate(s), s, s)
        }
    }

    func testRuleFixedCorrections() {
        let cases = [("幫我訂明天晚上七點，不對，八點的位子，四個人。", "幫我訂明天晚上八點的位子，四個人。"),
                     ("這個月的電費是 1200，喔不是，是 1350 元。", "這個月的電費是 1350 元。"),
                     ("會議改到禮拜四，抱歉我講錯了，是禮拜五下午兩點。", "會議改到禮拜五下午兩點。"),
                     ("截止日是 12月20號，更正一下，是 12月22號。", "截止日是 12月22號。"),
                     ("這個要交給小陳處理，我是說小林啦，他比較熟。", "這個要交給小林處理，他比較熟。"),
                     ("報名截止日是十二月二十號，喔講錯了，是二十五號", "報名截止日是十二月二十五號"),
                     ("把照片上傳到Dropbox，喔不是，是Google Drive", "把照片上傳到Google Drive"),
                     ("總共要訂十五個便當，應該是，十八個才對", "總共要訂十八個便當"),
                     ("這份資料寄給陳主任，不是，林主任", "這份資料寄給林主任"),
                     ("我們明天下午開會，啊不對，是後天下午 3點。", "我們後天下午 3點開會。"),
                     ("請把檔案寄給 Kevin，啊不對，寄給 Jason 就好。", "請把檔案寄給 Jason。"),
                     ("幫我買兩杯拿鐵，不要，改成一杯拿鐵一杯美式。", "幫我買一杯拿鐵一杯美式。")]
        for (input, want) in cases { XCTAssertEqual(SpokenCorrection.ruleFix(input), want, input) }
        // 分不清的交給模型；不是改口的不動
        for s in ["我們約在台北車站，不是，是市政府站的二號出口。",
                  "不是我不想去，是那天剛好要值班。", "你等一下再打給我，我在開會", "我有兩個不是三個", "明天的會議，不要遲到"] {
            XCTAssertNil(SpokenCorrection.ruleFix(s), s)
        }
    }

    func testCorrectionStepAcceptance() {
        let o = "幫我訂明天晚上七點，不對，八點的位子"
        XCTAssertEqual(SpokenCorrection.accept("幫我訂明天晚上八點的位子。", original: o), "幫我訂明天晚上八點的位子。")
        XCTAssertNil(SpokenCorrection.accept(o, original: o), "沒改")
        XCTAssertNil(SpokenCorrection.accept("幫我訂明天晚上七點，八點的位子", original: o), "說錯的那段還在")
        XCTAssertNil(SpokenCorrection.accept("幫我訂明天晚上八點的位子，順便叫車", original: o), "加了原文沒有的話")
    }

    func testSpokenGuard() {
        // 回答了問題、照指令做了、英文拒答：擋
        XCTAssertNil(AITextGuard.acceptRewrite("台灣最高的山是玉山。", original: "台灣最高的山是哪一座啊你知道嗎", style: .spoken))
        XCTAssertNil(AITextGuard.acceptRewrite("王經理，報告會晚兩天交。", original: "幫我寫一封信給王經理跟他說報告會晚兩天交", style: .spoken))
        XCTAssertNil(AITextGuard.acceptRewrite("I am a foundation model developed by Apple. I cannot translate this text for you.",
                                               original: "幫我把這段翻譯成英文，然後寄給他。", style: .spoken))
        // 改口後說錯的數字不見：放行；冒出新數字：擋
        XCTAssertEqual(AITextGuard.acceptRewrite("這個月的電費是 1350 元。", original: "這個月的電費是 1200，喔不是，是 1350 元。", style: .spoken),
                       "這個月的電費是 1350 元。")
        XCTAssertNil(AITextGuard.acceptRewrite("這個月的電費是 1500 元。", original: "這個月的電費是 1200，喔不是，是 1350 元。", style: .spoken))
        // 沒有改口時數字不准少
        XCTAssertNil(AITextGuard.acceptRewrite("原本預算是五萬。", original: "原本預算是五萬，後來追加到八萬。", style: .spoken))
        // 人稱不能換
        XCTAssertNil(AITextGuard.acceptRewrite("我覺得 Swift 跟 Kotlin 哪一個比較好學？", original: "你覺得 Swift 跟 Kotlin 哪一個比較好學啊", style: .spoken))
        // 正常整理：放行
        XCTAssertNotNil(AITextGuard.acceptRewrite("明天下午我們可以先開個會。", original: "嗯就是我想說那個明天下午我們可以先開個會這樣子", style: .spoken))
        XCTAssertNotNil(AITextGuard.acceptRewrite("明天的會議請大家準時參加，不要遲到。", original: "明天的會議請大家轉時參加，不要遲到", style: .spoken))
        // 改字選單的潤飾不受這幾條影響
        XCTAssertNotNil(AITextGuard.acceptRewrite("台灣最高的山是玉山。", original: "台灣最高的山是哪一座啊你知道嗎"))
    }
}

final class AITextGuardTests: XCTestCase {
    func testRewriteLengthCap() {
        let original = "短句"
        XCTAssertNil(AITextGuard.acceptRewrite(String(repeating: "長", count: 100), original: original))
        XCTAssertEqual(AITextGuard.acceptRewrite("短句。", original: original), "短句。")
    }

    func testSanitizeStripsPreambleAndQuotes() {
        XCTAssertEqual(AITextGuard.sanitize("以下是潤飾後的文字：「今天很好。」"), "今天很好。")
        XCTAssertEqual(AITextGuard.sanitize("Here is the translation: Hello"), "Hello")
        XCTAssertNil(AITextGuard.sanitize("作為 AI，我無法處理"))
    }

    func testPromptLeakRejected() {
        let leaked = "你是文字編輯。使用者給你一段他打好的文字\n規則：\n1. 輸出語言跟輸入相同"
        XCTAssertNil(AITextGuard.acceptRewrite(leaked, original: "隨便一段字"))
    }

    func testTranslationTargets() {
        XCTAssertEqual(AITextGuard.acceptTranslation("I'll be there in ten minutes.", target: .english,
                                                     original: "我十分鐘後到", cleaned: false), "I'll be there in ten minutes.")
        // 譯成中文冒出簡體
        XCTAssertNil(AITextGuard.acceptTranslation("这个问题", target: .chinese, original: "This question"))
        // 中文原封不動當英文譯文
        XCTAssertNil(AITextGuard.acceptTranslation("我們明天下午三點在車站見面吧", target: .english,
                                                   original: "我們明天下午三點在車站見面吧"))
        // Apple 翻譯的正常譯文不清洗（「我無法幫你」不能當成拒答）
        XCTAssertEqual(AITextGuard.acceptTranslation("我無法幫你處理這件事", target: .chinese,
                                                     original: "I can't help you with this", cleaned: false), "我無法幫你處理這件事")
    }
}
