import AppKit

/// 可以單獨當快捷鍵的修飾鍵（docs/dictation.md §2）：只收右邊的 ⌥、⌘。單獨按不會打出字，左手常用的左邊那顆不會被佔用。
/// rawValue 是鍵碼
enum SoloModifier: UInt32, CaseIterable {
    case rightOption = 61, rightCommand = 54

    var flag: NSEvent.ModifierFlags { self == .rightOption ? .option : .command }
    /// 事件旗標裡「右邊那顆按著」的位元（IOKit 的 NX_DEVICERALTKEYMASK、NX_DEVICERCMDKEYMASK）
    var deviceBit: UInt { self == .rightOption ? 0x40 : 0x10 }
    /// 所有「哪一顆修飾鍵按著」的位元
    static let deviceBits: UInt = 0x207F

    var display: String {
        self == .rightOption ? MeetingLanguage.ui(zh: "右 ⌥", en: "Right ⌥") : MeetingLanguage.ui(zh: "右 ⌘", en: "Right ⌘")
    }
}

/// 單獨一顆修飾鍵的按下、放開判斷（純邏輯，給測試）。
/// 按著它又馬上按別的鍵（⌥E 打符號、⌘C 複製、⌥ 點一下）是一般的組合鍵：回 chord，取消這次語音輸入
struct ModifierTrigger {
    enum Action: Equatable { case down, up, chord }
    /// 按下後這麼久以內按了別的鍵才算組合鍵；更久是說話時不小心碰到，不取消
    static let chordWindow: TimeInterval = 1

    let key: SoloModifier
    private(set) var isDown = false
    /// 這次按下有效（還沒被當成組合鍵）
    private var active = false
    private var downAt: TimeInterval = 0

    init(key: SoloModifier) { self.key = key }

    mutating func flagsChanged(keyCode: UInt32, flags: NSEvent.ModifierFlags, at time: TimeInterval) -> Action? {
        let device = flags.rawValue & SoloModifier.deviceBits
        let others = !flags.intersection([.control, .option, .shift, .command]).subtracting(key.flag).isEmpty
            || device & ~key.deviceBit != 0
        guard keyCode == key.rawValue else { return others ? interrupt(at: time) : nil }
        // 有些遠端桌面送來的事件不帶「哪一顆」的位元：同一顆的事件一次按下、一次放開輪流算
        let down = flags.contains(key.flag) && (device == 0 ? !isDown : device & key.deviceBit != 0)
        guard down != isDown else { return nil }
        if down {
            guard !others else { return nil }   // 已經按著別的修飾鍵（⌃⌥⌘R 這類）
            isDown = true
            active = true
            downAt = time
            return .down
        }
        isDown = false
        defer { active = false }
        return active ? .up : nil
    }

    /// 按了一般的鍵或滑鼠。Esc 是取消，不限時間（按著修飾鍵時，另外註冊的 Esc 收不到）
    mutating func otherInput(isEscape: Bool = false, at time: TimeInterval) -> Action? {
        guard isEscape else { return interrupt(at: time) }
        guard isDown, active else { return nil }
        active = false
        return .chord
    }

    private mutating func interrupt(at time: TimeInterval) -> Action? {
        guard isDown, active, time - downAt < Self.chordWindow else { return nil }
        active = false
        return .chord
    }
}

/// 在所有 App 裡聽單獨一顆修飾鍵。Carbon 的快捷鍵認不得單獨的修飾鍵，改用 NSEvent 的監看：只看、不攔，
/// 不會拖慢或吃掉使用者打的字；別的 App 裡要有輔助使用權限才收得到，還沒允許就每 2 秒看一次，允許後自動開始。
@MainActor
final class ModifierKeyMonitor {
    private var trigger: ModifierTrigger
    private let handler: (ModifierTrigger.Action) -> Void
    private var monitors: [Any] = []
    private var retry: Timer?

    var isActive: Bool { !monitors.isEmpty }

    init(key: SoloModifier, handler: @escaping (ModifierTrigger.Action) -> Void) {
        trigger = ModifierTrigger(key: key)
        self.handler = handler
        install()
        guard !isActive else { return }
        retry = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.install() }
        }
        // 允許後晚半秒開始聽沒差別，讓系統把喚醒跟別的計時器合併
        retry?.tolerance = 0.5
    }

    func stop() {
        retry?.invalidate()
        retry = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    private func install() {
        guard monitors.isEmpty, TextInserter.isTrusted else { return }
        retry?.invalidate()
        retry = nil
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown]
        // 別的 App 在前面用 global，隨口自己在前面用 local
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] in self?.handle($0) }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.handle(event)
            return event
        }) { monitors.append(local) }
    }

    private func handle(_ event: NSEvent) {
        let action = switch event.type {
        case .flagsChanged: trigger.flagsChanged(keyCode: UInt32(event.keyCode), flags: event.modifierFlags, at: event.timestamp)
        case .keyDown: trigger.otherInput(isEscape: event.keyCode == 53, at: event.timestamp)
        default: trigger.otherInput(at: event.timestamp)
        }
        if let action { handler(action) }
    }
}
