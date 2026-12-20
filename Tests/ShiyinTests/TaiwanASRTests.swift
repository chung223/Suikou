import XCTest
@testable import Shiyin

/// 台灣版辨識的後處理（docs/dictation.md §4）：標點從系統辨識搬過來、模型輸出清理
final class TaiwanASRTests: XCTestCase {
    func testPunctuationTransfer() {
        let cases: [(String, String, String)] = [
            // 系統辨識（有標點、英文錯）、台灣版（沒標點）、結果
            ("這個 branch 我晚點再 merge，你先不要動。", "這個 branch 我晚點再 merge 你先不要動", "這個 branch 我晚點再 merge，你先不要動。"),
            ("我把 screenshot貼在 slake的頻道裏了。", "我把 screenshot 貼在 slack 的頻道裡了", "我把 screenshot 貼在 slack 的頻道裡了。"),
            ("你可以幫我 debug 一下這個 function 嗎？", "你可以幫我 debug 一下這個 function 嗎", "你可以幫我 debug 一下這個 function 嗎？"),
            // 系統少聽一個詞、數字寫法不同：照對到的字放
            ("明天3點，開會。", "明天下午三點開會", "明天下午三點，開會。"),
            ("好啊，那我晚點把檔案傳給你喔，你再看一下", "好啊那我晚點把檔案傳給你喔你再看一下有沒有問題", "好啊，那我晚點把檔案傳給你喔，你再看一下有沒有問題"),
            // 系統沒標點：不動；台灣版已經有標點：不重複
            ("明天開會", "明天開會", "明天開會"),
            ("明天開會。", "明天開會。", "明天開會。"),
            // 數字裡的冒號、小數點不是標點
            ("飛機是晚上11:50起飛。", "飛機是晚上11點50分起飛", "飛機是晚上11點50分起飛。"),
            ("大概3.5小時，", "大概3點5小時", "大概3點5小時，"),
            // 句尾標點一律放最後（系統最後幾個字沒聽到）
            ("我已經放到。", "我已經放到 Google Drive 了", "我已經放到 Google Drive 了。"),
        ]
        for (system, taiwan, expected) in cases {
            XCTAssertEqual(PunctuationTransfer.apply(from: system, to: taiwan), expected, system)
        }
    }

    func testClean() {
        XCTAssertEqual(TaiwanASR.clean("<|zh|><|NEUTRAL|><|Speech|><|woitn|>这个 branch 我晚点再 merge 你先不要动"),
                       "這個 branch 我晚點再 merge 你先不要動")
        XCTAssertEqual(TaiwanASR.clean("<|zh|><|woitn|>我 们  明天 见"), "我們明天見")
        XCTAssertEqual(TaiwanASR.clean("<|zh|><|woitn|>"), "")
        XCTAssertEqual(TaiwanASR.clean("<|zh|><|woitn|>请在十二月二十六号下午五点前交"), "請在12月26號下午5點前交")
    }

    /// 匯入檢查：必要的檔、ready.json、manifest.sha256 逐檔核對；zip 裡包一層也找得到
    func testImportVerify() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("twasr-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let model = root.appendingPathComponent("包一層/sensevoice-small-g1")
        var lines: [String] = []
        for file in TaiwanASRModel.requiredFiles {
            let url = model.appendingPathComponent(file)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(file.utf8).write(to: url)
            lines.append("\(try TaiwanASRModel.sha256(url))  \(file)")
        }
        try fm.createDirectory(at: model.appendingPathComponent("SenseVoiceSmall.mlmodelc"), withIntermediateDirectories: true)
        try lines.joined(separator: "\n").write(to: model.appendingPathComponent("manifest.sha256"), atomically: true, encoding: .utf8)

        XCTAssertEqual(TaiwanASRModel.findModelFolder(in: root)?.standardizedFileURL, model.standardizedFileURL)
        XCTAssertThrowsError(try TaiwanASRModel.verify(model))   // 沒有 ready.json
        try #"{"format":1,"guardRevision":1}"#.write(to: model.appendingPathComponent("ready.json"), atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try TaiwanASRModel.verify(model))   // 前處理沒修過
        try #"{"format":1,"guardRevision":2}"#.write(to: model.appendingPathComponent("ready.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(try TaiwanASRModel.verify(model).count, 64)
        try Data("壞掉".utf8).write(to: model.appendingPathComponent("vocab.json"))
        XCTAssertThrowsError(try TaiwanASRModel.verify(model))   // 核對不一致
    }
}
