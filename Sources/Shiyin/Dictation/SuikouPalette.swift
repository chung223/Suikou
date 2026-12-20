import AppKit
import SwiftUI

/// 隨口的配色（docs/dictation.md §12）：莫蘭迪低彩度，底色不用純白純黑，深色是同一套的夜晚版。
/// 暫定值，等圖示定了再從圖示取色微調。
enum SuikouPalette {
    static let paper = dynamic(light: 0xF4F1EC, dark: 0x1E2124)       // 底
    static let sidebar = dynamic(light: 0xECE7DF, dark: 0x25292D)     // 側欄
    static let panel = dynamic(light: 0xFBF9F6, dark: 0x272B2F)       // 面板
    static let ink = dynamic(light: 0x2E2C2A, dark: 0xECE8E2)         // 主文字
    static let inkSoft = dynamic(light: 0x6F6A64, dark: 0xA39D95)     // 次文字
    static let clay = dynamic(light: 0x965F49, dark: 0xC68E76)        // 強調（陶土）；淺色 12-20 從 A9735C 調深：按鈕白字對比 3.97→5.2、紙底上的字 3.5→4.6
    static let sage = dynamic(light: 0x869484, dark: 0x9DAA9B)        // 輔助（霧灰綠）
    static let ember = dynamic(light: 0xB85C48, dark: 0xD2765F)       // 錄音中、聆聽中（陶土紅）
    // 按鈕底（上面放白字）：macOS 畫填色按鈕會比設定的亮約 +17/+20/+18（12-21 截圖量），所以設得比想要的暗
    static let emberFill = dynamic(light: 0x9E3F30, dark: 0x9E3F30)   // 陶土紅按鈕：畫出約 #AF5342，白字約 5.1（原本深色 D2765F 不到 3）
    static let clayFill = dynamic(light: 0x8C4E3A, dark: 0x8C4E3A)    // 陶土按鈕：畫出約 #9D624C，白字約 4.9；字和圖示照用 clay
    static let hairline = dynamic(light: 0xE4DED5, dark: 0x363B40)    // 細框線

    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(dark) : rgb(light)
        })
    }

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension Color {
    /// 錄音中的紅點、停止錄音鈕：隨口用陶土紅（docs/dictation.md §12），拾音原版照舊用系統紅。
    /// 出錯的紅（失敗、錯誤訊息）不換，才分得出「在錄」和「壞了」
    static var recordingDot: Color { Brand.isSuikou ? SuikouPalette.ember : .red }
    /// 錄音紅當按鈕底（停止錄音）：深色模式暗一點，白字才看得清楚
    static var recordingFill: Color { Brand.isSuikou ? SuikouPalette.emberFill : .red }
}
