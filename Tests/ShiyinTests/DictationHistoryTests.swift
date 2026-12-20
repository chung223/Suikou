import XCTest
@testable import Shiyin

/// 語音輸入紀錄（docs/dictation.md §5）
@MainActor
final class DictationHistoryTests: XCTestCase {
    private var file: URL!

    override func setUp() async throws {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID().uuidString).json")
    }

    override func tearDown() async throws {
        DictationHistory.flushWrites()
        try? FileManager.default.removeItem(at: file)
    }

    /// 新的在前；聽到的跟打出去的一樣就不存；空白不記；存檔後另一個實例讀得回來
    func testAddAndPersist() {
        let history = DictationHistory(file: file)
        history.add("第一句。", heard: "第一句", app: "LINE")
        history.add("第二句", heard: "第二句", app: nil)
        history.add("   ", heard: "嗯", app: "LINE")
        history.add("明日會議改至下午三點。", heard: "改正式一點", app: "文字編輯", kind: .edit)
        XCTAssertEqual(history.entries.map(\.text), ["明日會議改至下午三點。", "第二句", "第一句。"])
        XCTAssertEqual(history.entries[2].heard, "第一句")
        XCTAssertNil(history.entries[1].heard)
        XCTAssertEqual(history.entries[0].kind, .edit)

        DictationHistory.flushWrites()
        let reloaded = DictationHistory(file: file)
        reloaded.load()
        // 時間存到秒（iso8601），比對內容就好
        XCTAssertEqual(reloaded.entries.map(\.id), history.entries.map(\.id))
        XCTAssertEqual(reloaded.entries.map(\.text), history.entries.map(\.text))
        XCTAssertEqual(reloaded.entries.map(\.heard), history.entries.map(\.heard))
        XCTAssertEqual(reloaded.entries.map(\.app), history.entries.map(\.app))
    }

    /// 超過 30 天的刪掉，最多 2000 筆
    func testPrune() {
        let history = DictationHistory(file: file)
        let now = Date()
        history.add("很久以前", heard: nil, app: nil, now: now.addingTimeInterval(-31 * 86_400))
        history.add("上禮拜", heard: nil, app: nil, now: now.addingTimeInterval(-7 * 86_400))
        history.prune(now: now)
        XCTAssertEqual(history.entries.map(\.text), ["上禮拜"])

        for i in 0..<(DictationHistory.maxEntries + 5) { history.add("第 \(i) 句", heard: nil, app: nil, now: now) }
        XCTAssertEqual(history.entries.count, DictationHistory.maxEntries)
        XCTAssertEqual(history.entries.first?.text, "第 \(DictationHistory.maxEntries + 4) 句")
    }

    /// 搜尋打出去的字、聽到的、App 名稱；每個詞都要有；英文不分大小寫
    func testSearchDeleteClear() {
        let history = DictationHistory(file: file)
        history.add("報價單週五前確認", heard: "報價單禮拜五前確認", app: "Mail")
        history.add("Please confirm the quote", heard: "翻成英文", app: "LINE", kind: .edit)
        history.add("晚點把檔案傳給你", heard: nil, app: "LINE")
        XCTAssertEqual(history.search("禮拜五").map(\.app), ["Mail"])
        XCTAssertEqual(history.search("line 檔案").map(\.text), ["晚點把檔案傳給你"])
        XCTAssertEqual(history.search("QUOTE").count, 1)
        XCTAssertEqual(history.search("  ").count, 3)

        history.delete(history.entries[0].id)
        XCTAssertEqual(history.entries.count, 2)
        history.clear()
        XCTAssertTrue(history.entries.isEmpty)
        DictationHistory.flushWrites()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }
}
