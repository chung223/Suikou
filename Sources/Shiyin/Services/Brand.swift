import Foundation

/// 分支版「隨口」的身分（docs/dictation.md §0）：從 Info.plist 讀，沒寫就是原本的拾音。
/// 原始碼不改「拾音」字樣，顯示名稱在 scripts/suikou/build.sh 建置時替換；這裡只管資料放哪、鑰匙圈用哪個名字，
/// 讓隨口跟官方拾音裝在同一台時不共用資料。
enum Brand {
    /// bundle id（官方版 com.weiwei.shiyin）；沒有 bundle（swift test）時當成官方版
    static let bundleID = Bundle.main.bundleIdentifier ?? "com.weiwei.shiyin"
    /// Application Support 底下的資料夾名（官方版 Shiyin）
    static let homeFolder = (Bundle.main.object(forInfoDictionaryKey: "SuikouHomeFolder") as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Shiyin"
    /// 鑰匙圈服務名稱的前綴：官方版維持 com.weiwei.shiyin，分支版跟著自己的 bundle id
    /// 隨口（分支版）：不推原作者的拾音雲端帳號（引導不放帳號頁、不跳登入彈窗）
    static var isSuikou: Bool { homeFolder == "Suikou" }
    static var keychainPrefix: String { bundleID.hasPrefix("com.weiwei.shiyin") ? "com.weiwei.shiyin" : bundleID }
}
