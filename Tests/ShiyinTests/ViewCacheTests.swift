import XCTest
@testable import Shiyin

/// 主視窗少算幾次的快取（2026-12-21）：結果要跟每次重算一模一樣
final class ViewCacheTests: ShiyinTestCase {
    /// 月份標題記住之後同一個月份回一樣的字；換介面語言照新的語言重算
    @MainActor
    func testMonthTitleCacheFollowsInterfaceLanguage() {
        defer { MeetingLanguage.testInterface = "zh-Hant" }
        MeetingLanguage.testInterface = "zh-Hant"
        let zh = AppModel.monthTitle("2026-11")
        XCTAssertEqual(AppModel.monthTitle("2026-11"), zh)
        XCTAssertTrue(zh.contains("2026") && zh.contains("11"))
        MeetingLanguage.testInterface = "en"
        let en = AppModel.monthTitle("2026-11")
        XCTAssertNotEqual(en, zh)
        XCTAssertTrue(en.contains("November"))
        MeetingLanguage.testInterface = "zh-Hant"
        XCTAssertEqual(AppModel.monthTitle("2026-11"), zh)
        // 不是月份的照原樣
        XCTAssertEqual(AppModel.monthTitle("abc"), "abc")
    }

    /// 時間軸的格子：逐字稿沒變回上次的；改了一句（字數、低信心）就重算，結果同直接算
    @MainActor
    func testTimelineBarsCache() {
        func segment(_ seq: Int, _ start: Double, _ end: Double, _ text: String, low: Bool = false) -> Segment {
            Segment(meetingId: 1, seq: seq, start: start, end: end, text: text, lowConfidence: low)
        }
        var segments = [segment(0, 0, 2, "大家好"), segment(1, 2, 5, "今天討論三件事情"), segment(2, 5, 6, "好", low: true)]
        let cache = TimelineBar.BarsCache()
        XCTAssertEqual(cache.bars(for: segments), TimelineBar.bars(segments))
        XCTAssertEqual(cache.bars(for: segments), TimelineBar.bars(segments))
        segments[1].text = "今天"
        XCTAssertEqual(cache.bars(for: segments), TimelineBar.bars(segments))
        segments[0].lowConfidence = true
        XCTAssertEqual(cache.bars(for: segments), TimelineBar.bars(segments))
        XCTAssertEqual(cache.bars(for: []), TimelineBar.bars([]))
    }

    /// 詞彙頁群組那一排的數量：一次掃完的結果同逐組數（同一組記兩次只算一次）
    @MainActor
    func testGlossaryGroupCounts() {
        let terms = (1...5).map { GlossaryTerm(id: Int64($0), term: "詞\($0)") }
        let memberships: [Int64: [Int64]] = [1: [10], 2: [10, 20], 3: [20, 20], 4: []]
        let groups: (GlossaryTerm) -> [Int64] = { memberships[$0.id ?? -1] ?? [] }
        let counts = GlossaryPage.GroupCounts(terms: terms, groups: groups)
        let filters: [AppModel.GlossaryFilter] = [.all, .ungrouped, .group(10), .group(20), .group(30)]
        for filter in filters {
            let expected: Int = switch filter {
            case .all: terms.count
            case .ungrouped: terms.count { groups($0).isEmpty }
            case .group(let id): terms.count { groups($0).contains(id) }
            }
            XCTAssertEqual(counts.count(filter), expected, "\(filter)")
        }
        XCTAssertEqual(counts.count(.ungrouped), 2)
        XCTAssertEqual(counts.count(.group(20)), 2)
    }
}
