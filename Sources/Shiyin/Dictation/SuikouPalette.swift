import AppKit
import SwiftUI

/// 隨口的配色（docs/dictation.md §12）：莫蘭迪低彩度，底色不用純白純黑，深色是同一套的夜晚版。
/// 暫定值，等圖示定了再從圖示取色微調。
enum SuikouPalette {
    static let paper = dynamic(light: 0xF4F1EC, dark: 0x1E2124)       // 底
    static let panel = dynamic(light: 0xFBF9F6, dark: 0x272B2F)       // 面板
    static let ink = dynamic(light: 0x2E2C2A, dark: 0xECE8E2)         // 主文字
    static let inkSoft = dynamic(light: 0x6F6A64, dark: 0xA39D95)     // 次文字
    static let clay = dynamic(light: 0xA9735C, dark: 0xC68E76)        // 強調（陶土）
    static let sage = dynamic(light: 0x869484, dark: 0x9DAA9B)        // 輔助（霧灰綠）
    static let ember = dynamic(light: 0xB85C48, dark: 0xD2765F)       // 錄音中、聆聽中（陶土紅）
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
