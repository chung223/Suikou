#if DEBUG
import AppKit

/// 語音輸入的驗證指令（docs/dictation.md §10），由 DebugControl 轉過來：
/// - dictate start|stop|cancel|down|up [translate]：等於按下、放開（或點一下）快捷鍵；start/stop 是點一下開始、再按一下結束；
///   translate 是翻譯用的那顆
/// - dictatefile <wav> <輸出.json> [--paste] [speed=<倍速>]：音檔當麥克風跑完整流程；預設不貼，把結果寫進輸出
/// - dictatestate <輸出.json>：目前狀態
/// - dictatekeys on|off：on 時單獨的右 ⌥、右 ⌘、fn 只記下 down／up／chord（翻譯那顆前面多「translate 」）（看 dictatestate 的 keyEvents），不開麥克風
/// - dictateterms <詞,詞,…>|off：驗證用的詞彙表，加在使用者的詞彙表後面（不寫進資料庫）
/// - dictatellm <記錄.json> <回覆>|off：假 AI（潤飾、改寫都用它）：把送出去的提示詞寫進記錄，回固定的字
/// - dictatemodel <模型資料夾>|system|off：驗證用，台灣版辨識改用這個資料夾（system＝強制系統辨識；off＝照設定）
/// - dictatemodel import <zip 或資料夾>｜remove｜check｜catalog <網址>|off：匯入、移除、檢查更新同設定頁；catalog 設這台的清單網址
/// - dictatelive <輸出.json>：開會即時逐字稿的每一句，系統辨識與台灣版各自的字、有沒有採用、花多久；寫完清掉
/// - dictatefile 的輸出另有計時（毫秒）：finishMs 放開到系統辨識收尾、taiwanMs 台灣版辨識本身、taiwanWaitMs 收尾後還等台灣版多久、
///   taiwanEarly 是否用了放開時提早算的那份、deliverMs 放開到交出結果、recordMs 記進紀錄；--paste 時在 timing 裡，另有 insertMs 貼上
/// - dictatefile 另可加 select=<選取的文字>（當成有選字，走改寫）、app=<bundle id>（當成前景 App，依 App 調語氣）、
///   key=translate（當成按翻譯用的快捷鍵）
@MainActor
enum DictationDebug {
    static func handle(_ args: [String]) {
        let controller = DictationController.shared
        switch args[0] {
        case "dictate":
            let key: DictationKey = args.last == "translate" ? .translate : .main
            switch args.count > 1 ? args[1] : "" {
            case "start": controller.keyDown(key); controller.keyUp(key)   // 點一下：持續聽
            case "stop": controller.keyDown(key)
            case "cancel": controller.cancel()
            case "down": controller.keyDown(key)
            case "up": controller.keyUp(key)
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
                var info: [String: Any] = ["result": result, "seconds": Date().timeIntervalSince(began)]
                info.merge(DictationController.shared.debugASR) { a, _ in a }
                write(info, to: out)
                DictationController.shared.resultSink = nil
            }
            controller.start(source: source, translating: args.contains("key=translate"))
            if controller.phase == .idle {
                controller.resultSink = nil
                write(["error": controller.notice ?? "not started"], to: out)
            } else if paste {
                // 貼的版本：做完寫一次狀態
                Task { @MainActor in
                    while DictationController.shared.phase != .idle { try? await Task.sleep(for: .milliseconds(200)) }
                    try? await Task.sleep(for: .milliseconds(800))
                    // 加上計時（finishMs、taiwanWaitMs、deliverMs、recordMs、insertMs…），前後版本比較用
                    write(DictationController.shared.debugState.merging(["seconds": Date().timeIntervalSince(began)]) { a, _ in a }
                        .merging(["timing": DictationController.shared.debugASR]) { a, _ in a }, to: out)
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
        case "dictatemodel":
            guard args.count > 1 else { return }
            switch args[1] {
            case "off": TaiwanASRModel.debugDirectory = nil; TaiwanASRModel.debugForceSystem = false
            case "system": TaiwanASRModel.debugDirectory = nil; TaiwanASRModel.debugForceSystem = true
            case "import" where args.count > 2: TaiwanASRModel.shared.importModel(from: URL(fileURLWithPath: args[2]))
            case "remove": TaiwanASRModel.shared.remove()
            case "check": TaiwanASRModel.shared.checkForUpdate(manual: true)
            case "catalog" where args.count > 2:   // 設這台的清單網址（off＝清掉）；網址不要寫進 repo
                if args[2] == "off" { UserDefaults.standard.removeObject(forKey: TaiwanASRModel.catalogKey) }
                else { UserDefaults.standard.set(args[2], forKey: TaiwanASRModel.catalogKey) }
            default: TaiwanASRModel.debugDirectory = URL(fileURLWithPath: args[1]); TaiwanASRModel.debugForceSystem = false
            }
        case "dictatelive":
            guard args.count > 1 else { return }
            write(["lines": TaiwanLive.debugLines], to: args[1])
            TaiwanLive.debugLines = []
        case "dictateterms":
            guard args.count > 1 else { return }
            DictationPolisher.debugTerms = args[1] == "off" ? [] : args[1].split(separator: ",").map(String.init)
        case "dictatekeys":
            DictationHotKey.shared.debugEvents = args.count > 1 && args[1] == "on" ? [] : nil
        case "dictatestate":
            guard args.count > 1 else { return }
            write(controller.debugState.merging(["keyEvents": DictationHotKey.shared.debugEvents ?? []]) { a, _ in a }, to: args[1])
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
