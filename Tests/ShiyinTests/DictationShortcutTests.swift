import AppKit
import XCTest
@testable import Shiyin

/// 錄語音輸入快捷鍵（docs/dictation.md §2）：不能用的按法要有提示，不能沒反應
final class DictationShortcutTests: XCTestCase {
    private func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                         characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
    }

    func testNeedsModifier() {
        XCTAssertNil(DictationShortcut.from(key(5, "g")))
        XCTAssertNil(DictationShortcut.from(key(5, "G", .shift)))
        XCTAssertEqual(DictationShortcut.from(key(2, "d", .option))?.display, "⌥D")
        XCTAssertEqual(DictationShortcut.from(key(49, " ", [.control, .option]))?.display, "⌃⌥Space")
        XCTAssertTrue(DictationShortcut.needsModifierHint(key(5, "g")).contains("G"))
    }

    func testSoloShortcut() {
        let right = DictationShortcut(solo: .rightOption)
        XCTAssertEqual(right.solo, .rightOption)
        XCTAssertTrue(right.display.contains("⌥"))
        XCTAssertEqual(DictationShortcut(stored: right.stored), right)
        XCTAssertEqual(DictationShortcut(stored: DictationShortcut(solo: .rightCommand).stored)?.solo, .rightCommand)
        XCTAssertNil(DictationShortcut.default.solo)
        XCTAssertNil(DictationShortcut(keyCode: 2, modifiers: 0, keyLabel: "D").solo)
    }

    /// 翻譯用的那顆：沒設過沒有作用；跟平常那顆一樣也沒有作用（顯示的鍵名不算）
    func testTranslateShortcut() {
        let d = UserDefaults.standard
        let keys = [DictationSettings.hotKeyKey, DictationSettings.translateHotKeyKey]
        let saved = keys.map { d.string(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { d.set(value, forKey: key) } }
        d.set(DictationShortcut(solo: .rightCommand).stored, forKey: DictationSettings.hotKeyKey)
        d.removeObject(forKey: DictationSettings.translateHotKeyKey)
        XCTAssertNil(DictationSettings.translateShortcut)
        d.set("", forKey: DictationSettings.translateHotKeyKey)
        XCTAssertNil(DictationSettings.translateShortcut)
        d.set(DictationShortcut(solo: .rightOption).stored, forKey: DictationSettings.translateHotKeyKey)
        XCTAssertEqual(DictationSettings.translateShortcut?.solo, .rightOption)
        d.set("54:0:別的名字", forKey: DictationSettings.translateHotKeyKey)
        XCTAssertNil(DictationSettings.translateShortcut)
        d.set("", forKey: DictationSettings.hotKeyKey)   // 平常的清掉，只用翻譯的也可以
        XCTAssertEqual(DictationSettings.translateShortcut?.solo, .rightCommand)
    }

    func testTranslateLanguagePick() {
        let choices: [AITranslateTarget] = [.english, .japanese]
        XCTAssertEqual(DictationSettings.pickTranslateLanguage(nil, from: choices), .english)
        XCTAssertEqual(DictationSettings.pickTranslateLanguage("ja", from: choices), .japanese)
        XCTAssertEqual(DictationSettings.pickTranslateLanguage("ko", from: choices), .english)   // 說的語言換了，原本選的不在清單裡
        XCTAssertNil(DictationSettings.pickTranslateLanguage("en", from: []))
    }

    /// 右 ⌘、右 ⌥ 兩顆同時在聽：按一顆，另一顆不能跟著動；先按著一顆再按另一顆，第一顆當組合鍵取消，第二顆不開始
    func testTwoSoloKeysDoNotInterfere() {
        var command = ModifierTrigger(key: .rightCommand), option = ModifierTrigger(key: .rightOption)
        let cmdDown = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | SoloModifier.rightCommand.deviceBit)
        let bothDown = NSEvent.ModifierFlags(rawValue: cmdDown.rawValue | NSEvent.ModifierFlags.option.rawValue | SoloModifier.rightOption.deviceBit)
        XCTAssertEqual(command.flagsChanged(keyCode: 54, flags: cmdDown, at: 0), .down)
        XCTAssertNil(option.flagsChanged(keyCode: 54, flags: cmdDown, at: 0))
        XCTAssertEqual(command.flagsChanged(keyCode: 61, flags: bothDown, at: 0.2), .chord)
        XCTAssertNil(option.flagsChanged(keyCode: 61, flags: bothDown, at: 0.2))
        XCTAssertNil(option.flagsChanged(keyCode: 61, flags: cmdDown, at: 0.4))
        XCTAssertNil(command.flagsChanged(keyCode: 54, flags: [], at: 0.6))
        XCTAssertNil(option.flagsChanged(keyCode: 54, flags: [], at: 0.6))
    }

    func testRecordingModifiers() {
        var held = HeldModifiers()
        // 右 ⌥、右 ⌘、fn 單獨可以；左 ⌥ 不行
        XCTAssertNil(held.change(to: "⌥", keyCode: 61))
        XCTAssertEqual(held.now, "⌥")
        XCTAssertEqual(held.change(to: "", keyCode: 61), .solo(.rightOption))
        XCTAssertNil(held.change(to: "⌘", keyCode: 54))
        XCTAssertEqual(held.change(to: "", keyCode: 54), .solo(.rightCommand))
        XCTAssertNil(held.change(to: "⌥", keyCode: 58))
        XCTAssertEqual(held.change(to: "", keyCode: 58), .unusable("⌥"))
        XCTAssertNil(held.change(to: "fn", keyCode: 63))
        XCTAssertEqual(held.change(to: "", keyCode: 63), .solo(.function))
        // fn 跟右 ⌥ 一起按：不算單獨
        XCTAssertNil(held.change(to: "fn", keyCode: 63))
        XCTAssertNil(held.change(to: "fn⌥", keyCode: 61))
        XCTAssertNil(held.change(to: "⌥", keyCode: 63))
        XCTAssertEqual(held.change(to: "", keyCode: 61), .unusable("fn⌥"))
        // 兩個先後按下、先後放開：回報整組；左右 ⌥ 一起按也不算單獨
        XCTAssertNil(held.change(to: "⌃", keyCode: 59))
        XCTAssertNil(held.change(to: "⌃⌥", keyCode: 61))
        XCTAssertNil(held.change(to: "⌥", keyCode: 59))
        XCTAssertEqual(held.change(to: "", keyCode: 61), .unusable("⌃⌥"))
        // 中間收到別的鍵（⇧G）：已經提示過，放開時不蓋掉
        XCTAssertNil(held.change(to: "⇧", keyCode: 56))
        held.key()
        XCTAssertNil(held.change(to: "", keyCode: 56))
        // 先單獨按一個鍵，再只按修飾鍵：照樣要提示
        held.key()
        XCTAssertNil(held.change(to: "⌃", keyCode: 59))
        XCTAssertEqual(held.change(to: "", keyCode: 59), .unusable("⌃"))
    }

    private let rightOption = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x40)
    private let bothOptions = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x60)
    private let leftOption = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x20)

    func testTriggerHoldAndRelease() {
        var t = ModifierTrigger(key: .rightOption)
        XCTAssertEqual(t.flagsChanged(keyCode: 61, flags: rightOption, at: 0), .down)
        XCTAssertNil(t.flagsChanged(keyCode: 61, flags: rightOption, at: 0.1))
        // 說了 3 秒後不小心碰到別的鍵：不取消
        XCTAssertNil(t.otherInput(at: 3))
        XCTAssertEqual(t.flagsChanged(keyCode: 61, flags: [], at: 4), .up)
        // 左邊那顆不算；Caps Lock 開著照樣可以用
        XCTAssertNil(t.flagsChanged(keyCode: 58, flags: leftOption, at: 5))
        XCTAssertNil(t.flagsChanged(keyCode: 58, flags: [], at: 6))
        XCTAssertEqual(t.flagsChanged(keyCode: 61, flags: rightOption.union(.capsLock), at: 7), .down)
        XCTAssertEqual(t.flagsChanged(keyCode: 61, flags: .capsLock, at: 8), .up)
    }

    func testTriggerIgnoresChords() {
        var t = ModifierTrigger(key: .rightOption)
        // 右 ⌥＋E：取消，放開時不再送
        XCTAssertEqual(t.flagsChanged(keyCode: 61, flags: rightOption, at: 0), .down)
        XCTAssertEqual(t.otherInput(at: 0.2), .chord)
        XCTAssertNil(t.otherInput(at: 0.3))
        XCTAssertNil(t.flagsChanged(keyCode: 61, flags: [], at: 0.4))
        // 按著又加 ⌘、又加左 ⌥
        XCTAssertEqual(t.flagsChanged(keyCode: 61, flags: rightOption, at: 1), .down)
        XCTAssertEqual(t.flagsChanged(keyCode: 55, flags: rightOption.union(.command), at: 1.1), .chord)
        XCTAssertNil(t.flagsChanged(keyCode: 61, flags: .command, at: 1.2))
        XCTAssertEqual(t.flagsChanged(keyCode: 61, flags: rightOption, at: 2), .down)
        XCTAssertEqual(t.flagsChanged(keyCode: 58, flags: bothOptions, at: 2.1), .chord)
        XCTAssertNil(t.flagsChanged(keyCode: 61, flags: leftOption, at: 2.2))
        // 先按著 ⌘ 再按右 ⌥：不開始
        XCTAssertNil(t.flagsChanged(keyCode: 61, flags: rightOption.union(.command), at: 3))
        XCTAssertNil(t.flagsChanged(keyCode: 61, flags: .command, at: 3.1))
        // Esc 不限時間都取消
        XCTAssertEqual(t.flagsChanged(keyCode: 61, flags: rightOption, at: 4), .down)
        XCTAssertEqual(t.otherInput(isEscape: true, at: 9), .chord)
        XCTAssertNil(t.flagsChanged(keyCode: 61, flags: [], at: 9.5))
    }

    /// fn 沒有「哪一顆」的位元；fn＋方向鍵、fn＋別的修飾鍵是一般組合鍵
    func testFunctionKey() {
        let fn = DictationShortcut(solo: .function)
        XCTAssertEqual(fn.stored, "63:0:fn")
        XCTAssertEqual(DictationShortcut(stored: "63:0:fn")?.solo, .function)
        XCTAssertEqual(fn.display, "fn")

        var t = ModifierTrigger(key: .function)
        XCTAssertEqual(t.flagsChanged(keyCode: 63, flags: .function, at: 0), .down)
        XCTAssertNil(t.flagsChanged(keyCode: 63, flags: .function, at: 0.1))   // 同一個狀態重複送不算放開
        XCTAssertEqual(t.flagsChanged(keyCode: 63, flags: [], at: 2), .up)
        XCTAssertEqual(t.flagsChanged(keyCode: 63, flags: .function, at: 3), .down)
        XCTAssertEqual(t.otherInput(at: 3.2), .chord)
        XCTAssertNil(t.flagsChanged(keyCode: 63, flags: [], at: 3.4))
        XCTAssertEqual(t.flagsChanged(keyCode: 63, flags: .function, at: 4), .down)
        XCTAssertEqual(t.flagsChanged(keyCode: 56, flags: [.function, .shift], at: 4.2), .chord)

        // 翻譯用右 ⌥、平常用 fn：按著 fn 再按右 ⌥，兩邊都不開始
        var option = ModifierTrigger(key: .rightOption)
        XCTAssertNil(option.flagsChanged(keyCode: 61, flags: rightOption.union(.function), at: 5))
    }

    func testFnSystemAction() {
        XCTAssertTrue(FnKeySystemAction.isOn(stored: nil))
        XCTAssertTrue(FnKeySystemAction.isOn(stored: 1))
        XCTAssertFalse(FnKeySystemAction.isOn(stored: 0))
    }

    /// 遠端桌面送來的事件可能不帶「哪一顆」的位元
    func testTriggerWithoutDeviceBits() {
        var t = ModifierTrigger(key: .rightCommand)
        XCTAssertEqual(t.flagsChanged(keyCode: 54, flags: .command, at: 0), .down)
        XCTAssertEqual(t.flagsChanged(keyCode: 54, flags: [], at: 1), .up)
        XCTAssertNil(t.flagsChanged(keyCode: 55, flags: .command, at: 2))
        XCTAssertNil(t.flagsChanged(keyCode: 55, flags: [], at: 3))
    }

    func testHeldLabel() {
        XCTAssertEqual(DictationShortcut.heldLabel([.control, .option, .shift, .command]), "⌃⌥⇧⌘")
        XCTAssertEqual(DictationShortcut.heldLabel(.capsLock), "")
    }
}
