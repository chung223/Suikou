import XCTest
@testable import Shiyin

/// 語音輸入照詞彙表修中文專有名詞（ChineseTermFix，docs/dictation.md §5）：同音字換回詞彙表的寫法，不確定的不動
final class ChineseTermFixTests: ShiyinTestCase {
    private let terms = ["四健會", "賴韋中", "拾音", "隨口", "高峰會", "Pastee"]

    private func fix(_ s: String) -> String { ChineseTermFix.apply(s, terms: terms).text }

    func testSoundAlikesReplaced() {
        XCTAssertEqual(fix("我們四件會下週開會"), "我們四健會下週開會")
        XCTAssertEqual(fix("請賴偉中回電"), "請賴韋中回電")          // 三個字以上不管聲調
        XCTAssertEqual(fix("用時音錄下來"), "用拾音錄下來")          // 兩個字聲調一樣
        XCTAssertEqual(fix("今年的高風會在台中"), "今年的高峰會在台中")
        XCTAssertEqual(ChineseTermFix.apply("四件會和時音", terms: terms).replaced, 2)
    }

    func testLeavesOthersAlone() {
        for s in ["水口很冷",             // 隨口 suí kǒu ≠ 水口 shuǐ kǒu
                  "這是一個事件",          // 沒有一個字相同
                  "四健會本來就對",
                  "純英文 hello world",
                  "實因為太忙"] {         // 拾音 shí yīn＝實因 shí yīn，但沒有一個字相同
            XCTAssertEqual(fix(s), s, s)
        }
    }

    func testEmptyGlossaryUntouched() {
        XCTAssertEqual(ChineseTermFix.apply("四件會", terms: []), .init(text: "四件會", replaced: 0))
    }

    func testReadingIsMandarinPinyin() {
        XCTAssertEqual(ChineseTermFix.reading("健", tones: false), "jian")
        XCTAssertEqual(ChineseTermFix.reading("件", tones: true), ChineseTermFix.reading("健", tones: true))
    }
}
