import Foundation
import XCTest
@testable import Shiyin

/// 閒著時少醒來（2026-12-21）：哪些 Timer、迴圈在什麼情況下該跑；jobs 表的寫入會叫醒工作線
final class IdleWakeTests: ShiyinTestCase {
    /// 只在寫入的執行緒上加一，測試的執行緒讀
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func add() { lock.lock(); value += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }

    private struct Boom: Error {}

    /// 排工作、領工作、做完都會通知；別的表的寫入、只讀不會；同一個交易只通知一次；退回的交易不通知
    func testJobsObserverFiresOnJobWritesOnly() throws {
        let db = try makeDatabase()
        let counter = Counter()
        try db.observeJobs { counter.add() }
        let meeting = try insertMeeting(db)
        XCTAssertEqual(counter.count, 0, "別的表的寫入不該叫醒")

        let job = try db.enqueue(meeting, kind: .transcribe)
        XCTAssertEqual(counter.count, 1)
        _ = try db.activeJobs()
        _ = try db.claimNext(lane: .llm)   // 這條線沒有排隊的：只讀，不寫
        XCTAssertEqual(counter.count, 1, "只讀不該叫醒")

        _ = try XCTUnwrap(db.claimNext(lane: .transcribe))
        XCTAssertEqual(counter.count, 2)
        try db.finish(job.id!, status: .done)
        XCTAssertEqual(counter.count, 3)

        try db.transaction {
            try db.enqueue(meeting, kind: .summarize)
            try db.enqueue(meeting, kind: .correct)
        }
        XCTAssertEqual(counter.count, 4, "同一個交易排兩個只通知一次")

        XCTAssertThrowsError(try db.transaction {
            try db.enqueue(meeting, kind: .clean)
            throw Boom()
        })
        XCTAssertEqual(counter.count, 4, "退回的交易不該叫醒")
    }

    /// 錄音島的 0.5 秒 Timer：有任何一件事在進行就跑，全都沒有才停
    @MainActor
    func testRecordingIslandTicksOnlyWhenNeeded() {
        XCTAssertFalse(RecordingIsland.needsTick(recording: false, prompt: false, flash: false, hint: false, visible: false))
        XCTAssertTrue(RecordingIsland.needsTick(recording: true, prompt: false, flash: false, hint: false, visible: false))
        XCTAssertTrue(RecordingIsland.needsTick(recording: false, prompt: true, flash: false, hint: false, visible: false))
        XCTAssertTrue(RecordingIsland.needsTick(recording: false, prompt: false, flash: true, hint: false, visible: false))
        XCTAssertTrue(RecordingIsland.needsTick(recording: false, prompt: false, flash: false, hint: true, visible: false))
        XCTAssertTrue(RecordingIsland.needsTick(recording: false, prompt: false, flash: false, hint: false, visible: true))
    }

    /// 偵測會議的 2 秒 Timer：打開時跑；關掉後還有上次留下的狀態也跑到清乾淨
    @MainActor
    func testMeetingDetectorTicksOnlyWhenNeeded() {
        XCTAssertTrue(MeetingDetector.needsTick(enabled: true, pending: false))
        XCTAssertTrue(MeetingDetector.needsTick(enabled: false, pending: true))
        XCTAssertFalse(MeetingDetector.needsTick(enabled: false, pending: false))
    }

    /// 雲端同步的定時迴圈沒打開就停；輔助使用權限允許後不再輪詢
    @MainActor
    func testLoopsStopWhenNothingToDo() {
        XCTAssertTrue(CloudRecords.keepsLooping(enabled: true))
        XCTAssertFalse(CloudRecords.keepsLooping(enabled: false))
    }
}
