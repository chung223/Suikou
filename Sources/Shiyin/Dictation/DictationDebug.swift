#if DEBUG
import AppKit

/// 語音輸入的驗證指令（docs/dictation.md §10），由 DebugControl 轉過來：
/// - dictate start|stop|cancel|down|up：等於按下、放開（或點一下）快捷鍵；start/stop 是點一下開始、再按一下結束
/// - dictatefile <wav> <輸出.json> [--paste] [speed=<倍速>]：音檔當麥克風跑完整流程；預設不貼，把結果寫進輸出
/// - dictatestate <輸出.json>：目前狀態
/// - dictateterms <詞,詞,…>|off：驗證用的詞彙表，加在使用者的詞彙表後面（不寫進資料庫）
/// - dictatellm <記錄.json> <回覆>|off：假 AI（潤飾、改寫都用它）：把送出去的提示詞寫進記錄，回固定的字
/// - dictatefile 另可加 select=<選取的文字>（當成有選字，走改寫）、app=<bundle id>（當成前景 App，依 App 調語氣）
@MainActor
enum DictationDebug {
    static func handle(_ args: [String]) {
        let controller = DictationController.shared
        switch args[0] {
        case "dictate":
            switch args.count > 1 ? args[1] : "" {
            case "start": controller.keyDown(); controller.keyUp()   // 點一下：持續聽
            case "stop": controller.keyDown()
            case "cancel": controller.cancel()
            case "down": controller.keyDown()
            case "up": controller.keyUp()
            default: break
            }
        case "dictatefile":
            guard args.count > 2 else { return }
            let url = URL(fileURLWithPath: args[1])
            let out = args[2]
            let paste = args.contains("--paste")
            let speed = args.first { $0.hasPrefix("speed=") }.flatMap { Double($0.dropFirst(6)) } ?? 1
            let source = FileSource(url: url, speed: speed)
            controller.debugSelection = args.first { $0.hasPrefix("select=") }.map { String($0.dropFirst(7)) }
            // app=<bundle id>：名稱用裝在這台的 App 的顯示名稱（紀錄裡看得到），沒裝就用 bundle id
            controller.debugApp = args.first { $0.hasPrefix("app=") }.map { arg in
                let id = String(arg.dropFirst(4))
                let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                    .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
                return AppTone.Target(bundleID: id, name: name)
            }
            let began = Date()
            source.onEnded = { Task { @MainActor in DictationController.shared.stop() } }
            controller.resultSink = paste ? nil : { result in
                write(["result": result, "seconds": Date().timeIntervalSince(began)], to: out)
                DictationController.shared.resultSink = nil
            }
            controller.start(source: source)
            if controller.phase == .idle {
                controller.resultSink = nil
                write(["error": controller.notice ?? "not started"], to: out)
            } else if paste {
                // 貼的版本：做完寫一次狀態
                Task { @MainActor in
                    while DictationController.shared.phase != .idle { try? await Task.sleep(for: .milliseconds(200)) }
                    try? await Task.sleep(for: .milliseconds(800))
                    write(DictationController.shared.debugState.merging(["seconds": Date().timeIntervalSince(began)]) { a, _ in a }, to: out)
                }
            }
        case "dictatellm":
            guard args.count > 1 else { return }
            if args[1] == "off" {
                DictationPolisher.debugGenerate = nil
            } else if args.count > 2 {
                let log = args[1]
                let reply = args[2...].joined(separator: " ")
                DictationPolisher.debugGenerate = { system, prompt in
                    write(["system": system, "prompt": prompt, "reply": reply], to: log)
                    return reply
                }
            }
        case "dictateterms":
            guard args.count > 1 else { return }
            DictationPolisher.debugTerms = args[1] == "off" ? [] : args[1].split(separator: ",").map(String.init)
        case "dictatestate":
            guard args.count > 1 else { return }
            write(controller.debugState, to: args[1])
        default:
            break
        }
    }

    private static func write(_ object: [String: Any], to path: String) {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
    }
}
#endif
