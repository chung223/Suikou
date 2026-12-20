import XCTest
@testable import Shiyin

/// 語音輸入的英文詞校正（EnglishTermFix，docs/dictation.md §5）：照共用的例子（shared/fixtures/english-term-fix.json，Windows 也照這份比），
/// 再用真的內建詞表（Resources/Suikou/English/english-words.txt）測幾句
final class EnglishTermFixTests: ShiyinTestCase {
    private var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    func testMatchesSharedFixture() throws {
        let data = try Data(contentsOf: root.appendingPathComponent("shared/fixtures/english-term-fix.json"))
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let dictionary = Set(try XCTUnwrap(doc["englishWords"] as? [String]))
        let cases = try XCTUnwrap(doc["cases"] as? [[String: Any]])
        XCTAssertGreaterThan(cases.count, 15)
        for item in cases {
            let got = EnglishTermFix.apply(item["input"] as? String ?? "", words: item["words"] as? [String] ?? [],
                                           isEnglishWord: { dictionary.contains($0) }).text
            XCTAssertEqual(got, item["expected"] as? String, item["name"] as? String ?? "")
        }
    }

    /// 真的詞表：拼錯的會猜，真的英文字不碰
    func testBundledWordList() throws {
        let words = try XCTUnwrap(EnglishTermFix.loadWords(root.appendingPathComponent("Resources/Suikou/English/english-words.txt")))
        XCTAssertGreaterThan(words.count, 60_000)
        let isWord: (String) -> Bool = { words.contains($0) }
        XCTAssertTrue(isWord("world"))
        XCTAssertFalse(isWord("xcold"))
        func fix(_ s: String) -> String { EnglishTermFix.apply(s, isEnglishWord: isWord).text }
        XCTAssertEqual(fix("我用 pithon 把 api 改好了，等等 comit"), "我用 Python 把 API 改好了，等等 commit")
        XCTAssertEqual(fix("這個 SWIFTUI 的 bug"), "這個 SwiftUI 的 bug")
        XCTAssertEqual(fix("老師說我已經 uptate好了。"), "老師說我已經 update好了。")
        XCTAssertEqual(fix("hello world"), "hello world")
        XCTAssertEqual(fix("他把 cash弄丟了。"), "他把 cash弄丟了。")
    }

    /// 沒有詞表＝只改大小寫與空格，不猜拼錯
    func testCaseOnlyWithoutDictionary() {
        XCTAssertEqual(EnglishTermFix.apply("我在 Xcold 把 swift ui 改好", isEnglishWord: nil).text, "我在 Xcold 把 SwiftUI 改好")
    }

    /// 純中文不動
    func testChineseOnlyUntouched() {
        let s = "今天天氣很好，我們下午三點開會。"
        XCTAssertEqual(EnglishTermFix.apply(s, isEnglishWord: nil), .init(text: s, replaced: 0))
    }
}
