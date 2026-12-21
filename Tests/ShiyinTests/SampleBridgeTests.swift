import XCTest
@testable import Shiyin

/// 語音輸入的錄音（SampleBridge）：放開時提早送台灣版辨識，靠「樣本數一樣＝內容一樣」決定能不能用那份結果
final class SampleBridgeTests: XCTestCase {
    /// 看一下不會拿走；之後取的跟看的一樣
    func testPeekDoesNotConsume() {
        let bridge = SampleBridge()
        bridge.keepsRecording = true
        bridge.push([0.1, 0.2, 0.3])
        let peeked = bridge.peekRecording()
        XCTAssertEqual(peeked, [0.1, 0.2, 0.3])
        XCTAssertEqual(bridge.takeRecording(), peeked)
        XCTAssertEqual(bridge.takeRecording(), [])
    }

    /// 看過之後又進來最後一包：取到的比看到的多，前面一段相同（只會往後加），提早算的那份不能用
    func testLateSamplesChangeCount() {
        let bridge = SampleBridge()
        bridge.keepsRecording = true
        bridge.push([Float](repeating: 0.1, count: 1_600))
        let peeked = bridge.peekRecording()
        bridge.push([Float](repeating: 0.2, count: 160))
        let taken = bridge.takeRecording()
        XCTAssertNotEqual(taken.count, peeked.count)
        XCTAssertEqual(Array(taken.prefix(peeked.count)), peeked)
    }

    /// 錄滿 5 分鐘後再進來的不收：樣本數不變，跟原本一樣
    func testFullRecordingIgnoresLateSamples() {
        let bridge = SampleBridge()
        bridge.keepsRecording = true
        let chunk = [Float](repeating: 0.1, count: 16_000 * 60)
        for _ in 0..<5 { bridge.push(chunk) }
        let peeked = bridge.peekRecording()
        bridge.push([0.5, 0.5])
        XCTAssertEqual(bridge.takeRecording().count, peeked.count)
    }

    /// reset 清掉錄音與「要錄」的旗標：上一次的聲音不會留到下一次
    func testResetClearsRecording() {
        let bridge = SampleBridge()
        bridge.keepsRecording = true
        bridge.push([0.1, 0.2])
        bridge.reset()
        XCTAssertEqual(bridge.peekRecording(), [])
        bridge.push([0.3])
        XCTAssertEqual(bridge.takeRecording(), [], "reset 後 keepsRecording 是關的")
    }
}
