// 本機潤飾的實考：真的叫這台 Mac 的 Apple 智慧，走跟語音輸入一樣的整條路，把最後會打出去的字寫成 JSONL，
// 用貼貼的 Bench/spoken-polish/score.py 計分（考題也在那裡；cases-blind.jsonl 只在最後驗收跑，不拿來調）。平常跳過。
//   SUIKOU_SPOKEN_BENCH=<考題 JSONL> SUIKOU_SPOKEN_OUT=<輸出 JSONL> SUIKOU_SPOKEN_REPS=3 swift test --filter SpokenPolishBench
// 翻譯：SUIKOU_TRANSLATE_LIVE=1 swift test --filter SpokenPolishBench
import XCTest
@testable import Shiyin

@MainActor
final class SpokenPolishBenchTests: ShiyinTestCase {
    func testLiveSpokenPolish() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let input = env["SUIKOU_SPOKEN_BENCH"], let output = env["SUIKOU_SPOKEN_OUT"] else { throw XCTSkip("要叫真的模型") }
        guard AppleModel.status == .ready else { throw XCTSkip("Apple 智慧不能用") }
        struct Case: Decodable { let id: String; let raw: String }
        let cases = try String(contentsOfFile: input, encoding: .utf8).split(separator: "\n")
            .map { try JSONDecoder().decode(Case.self, from: Data($0.utf8)) }
        FileManager.default.createFile(atPath: output, contents: nil)
        let handle = try XCTUnwrap(FileHandle(forWritingAtPath: output))
        defer { try? handle.close() }
        for c in cases {
            for rep in 0..<(Int(env["SUIKOU_SPOKEN_REPS"] ?? "") ?? 3) {
                AppleModel.prewarm()
                let started = Date()
                let r = await LocalPolisher.polish(c.raw) { try await AppleModel.respond($0, instructions: $1) }
                let row: [String: Any] = ["id": c.id, "rep": rep, "raw": c.raw, "out": r.text, "outcome": r.problem?.rawValue ?? "done",
                                          "ms": Int(Date().timeIntervalSince(started) * 1000)]
                try handle.write(contentsOf: JSONSerialization.data(withJSONObject: row) + Data("\n".utf8))
            }
        }
    }

    func testLiveTranslation() async throws {
        guard ProcessInfo.processInfo.environment["SUIKOU_TRANSLATE_LIVE"] != nil else { throw XCTSkip("要叫真的翻譯") }
        for target in [AITranslateTarget.english, .japanese] {
            for text in ["我十分鐘後到。", "明天下午 3點的會議改到星期四，請大家準時參加。", "我無法幫你處理這件事，抱歉。"] {
                let started = Date()
                let out = try await DictationTranslator.translate(text, from: .zh, to: target)
                print("翻譯 \(target.rawValue) \(Int(Date().timeIntervalSince(started) * 1000))ms \(text) → \(out)")
                XCTAssertFalse(out.isEmpty)
            }
        }
    }
}
