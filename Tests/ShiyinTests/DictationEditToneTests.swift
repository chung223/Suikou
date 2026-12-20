import XCTest
@testable import Shiyin

/// 選一段字用說的改（DictationEditor）、看 App 調語氣（AppTone）的提示詞（docs/dictation.md §5）
@MainActor
final class DictationEditToneTests: ShiyinTestCase {
    func testToneRules() {
        let line = AppTone.Target(bundleID: "jp.naver.line.mac", name: "LINE")
        XCTAssertEqual(AppTone.kind(of: line.bundleID), .chat)
        XCTAssertTrue(AppTone.rule(for: line)!.contains("聊天 App（LINE）"))
        XCTAssertTrue(AppTone.rule(for: .init(bundleID: "com.apple.mail", name: "郵件"))!.contains("正式"))
        XCTAssertTrue(AppTone.rule(for: .init(bundleID: "com.apple.Terminal", name: "終端機"))!.contains("保持原樣"))
        // 瀏覽器、不認得的 App：不加規則
        XCTAssertNil(AppTone.rule(for: .init(bundleID: "com.google.Chrome", name: "Chrome")))
    }

    func testToneRuleGoesIntoPolishPrompt() async throws {
        var captured = ""
        DictationPolisher.debugGenerate = { system, _ in captured = system; return "好的，我晚點傳給你" }
        defer { DictationPolisher.debugGenerate = nil }
        let out = try await DictationPolisher.polish("好的我晚點傳給你喔", language: .zh,
                                                     app: .init(bundleID: "jp.naver.line.mac", name: "LINE"))
        XCTAssertEqual(out, "好的，我晚點傳給你")
        XCTAssertTrue(captured.contains("8. 這段要打在聊天 App（LINE）"))
        XCTAssertTrue(captured.hasSuffix("以 JSON 輸出，欄位 text 放整理後的文字。"))
        // 不認得的 App：提示詞跟原本一字不差
        _ = try await DictationPolisher.polish("好的我晚點傳給你喔", language: .zh, app: .init(bundleID: "x.y", name: "X"))
        XCTAssertEqual(captured, DictationPolisher.systemPrompt(for: .zh))
    }

    /// agy 有時把 JSON 包在 text 裡回來：拆一層；正常的字不動
    func testUnwrapNestedJSON() {
        XCTAssertEqual(DictationPolisher.unwrap(#"{"text":"明日會議改至下午三點。"}"#), "明日會議改至下午三點。")
        XCTAssertEqual(DictationPolisher.unwrap("```json\n{\"text\": \"Hi\"}\n```"), "Hi")
        XCTAssertEqual(DictationPolisher.unwrap("  一般的字  "), "一般的字")
        XCTAssertEqual(DictationPolisher.unwrap("{不是 JSON}"), "{不是 JSON}")
    }

    func testEditPromptAndGuard() async throws {
        var captured = ""
        DictationPolisher.debugGenerate = { _, prompt in captured = prompt; return "Please confirm by Friday." }
        defer { DictationPolisher.debugGenerate = nil }
        let out = try await DictationEditor.rewrite("請在週五前確認", instruction: "翻成英文", language: .zh)
        XCTAssertEqual(out, "Please confirm by Friday.")
        XCTAssertTrue(captured.contains("<selection>\n請在週五前確認\n</selection>"))
        XCTAssertTrue(captured.contains("<instruction>\n翻成英文\n</instruction>"))
        // 輸出長得離譜（模型在長篇回答）：丟錯，原文不動
        DictationPolisher.debugGenerate = { _, _ in String(repeating: "字", count: 500) }
        do { _ = try await DictationEditor.rewrite("短", instruction: "改", language: .zh); XCTFail("應該丟錯") } catch {}
    }
}
