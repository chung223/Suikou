import AVFoundation
import Speech
import XCTest
@testable import Shiyin

/// 開會的即時逐字稿用台灣版（docs/dictation.md §4）：什麼時候採用、拿哪一段聲音
final class TaiwanLiveTests: XCTestCase {
    func testWeight() {
        XCTAssertEqual(TaiwanLive.weight("這個 branch 我晚點再 merge，你先不要動。"), 13)
        XCTAssertEqual(TaiwanLive.weight("12月26號"), 4)
        XCTAssertEqual(TaiwanLive.weight("，。 "), 0)
    }

    func testAccepts() {
        XCTAssertTrue(TaiwanLive.accepts("我們下週三開會討論預算", over: "我們下周三開會討論預算。"))
        XCTAssertFalse(TaiwanLive.accepts("", over: "我們下周三開會討論預算。"))        // 沒聽到
        XCTAssertFalse(TaiwanLive.accepts("我們下週", over: "我們下周三開會討論預算。"))    // 漏了一大段
        XCTAssertTrue(TaiwanLive.accepts("對", over: "對對對。"))                     // 很短的句子差一兩個字不算漏
        XCTAssertTrue(TaiwanLive.accepts("好那我們開始", over: "好。"))
    }

    private func feeder(keeps: Bool) -> LiveTranscriber.Feeder {
        let feeder = LiveTranscriber.Feeder()
        let (_, builder) = AsyncStream<AnalyzerInput>.makeStream()
        // 系統辨識只收 16 位元的聲音（送 Float32 會直接中止）
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: CaptureFormat.sampleRate, channels: 1, interleaved: false)!
        feeder.configure(builder: builder, format: format, keepsRecent: keeps)
        return feeder
    }

    /// 樣本的值＝它是第幾秒，拿出來就知道是哪一段（音量都一樣，切在找的範圍裡第一個安靜的地方）
    private func second(_ n: Int) -> [Float] { [Float](repeating: Float(n), count: 16_000) }

    func testTakeRecentFollowsPreviousSentence() {
        let feeder = feeder(keeps: true)
        for n in 0..<10 { feeder.feed(second(n)) }
        // 系統辨識第 2 秒才聽到字：前面漏聽的也要拿到
        let first = feeder.takeRecent(start: 2, end: 4)
        XCTAssertEqual(first.first, 0)
        XCTAssertEqual(Double(first.count) / 16_000, 4, accuracy: 0.5)
        // 接著上一句的結尾，不重複、不漏
        let next = feeder.takeRecent(start: 6, end: 8)
        XCTAssertEqual(next.first, first.last == 4 ? 4 : 3)
        XCTAssertEqual(Double(first.count + next.count) / 16_000, 8, accuracy: 0.5)
        // 時間超過現有的：給到最後；再要就沒有了
        XCTAssertEqual(feeder.takeRecent(start: 8, end: 99).last, 9)
        XCTAssertTrue(feeder.takeRecent(start: 0, end: 5).isEmpty)
    }

    func testCutsAtQuietPlace() {
        let feeder = feeder(keeps: true)
        feeder.feed([Float](repeating: 0.3, count: 16_000 * 2 + 3_200))   // 說到 2.2 秒
        feeder.feed([Float](repeating: 0, count: 3_200))                  // 靜音到 2.4 秒
        feeder.feed([Float](repeating: 0.3, count: 16_000))
        let clip = feeder.takeRecent(start: 0, end: 2.1)
        XCTAssertGreaterThanOrEqual(clip.count, 16_000 * 2 + 3_200)
        XCTAssertLessThanOrEqual(clip.count, 16_000 * 2 + 6_400)
    }

    func testLongSilenceIsSkippedAndCapped() {
        let feeder = feeder(keeps: true)
        for n in 0..<300 { feeder.feed(second(n)) }
        // 前面 290 秒都沒有字：只從第一個字前半秒開始，丟掉舊的之後時間照樣對
        let clip = feeder.takeRecent(start: 290, end: 292)
        XCTAssertEqual(clip.first, 289)
        XCTAssertEqual(Double(clip.count) / 16_000, 2.5, accuracy: 0.5)
        for n in 300..<600 { feeder.feed(second(n)) }
        XCTAssertLessThanOrEqual(feeder.takeRecent(start: 0, end: 600).count, 130 * 16_000)
        let off = self.feeder(keeps: false)
        off.feed(second(0))
        XCTAssertTrue(off.takeRecent(start: 0, end: 1).isEmpty)
    }
}
