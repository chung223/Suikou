import AppKit
import Observation
import Sparkle
import SwiftUI

/// 隨口的自動更新（Sparkle，docs/dictation.md §13）。版本清單和安裝檔放在 chung223/Suikou 的 GitHub Releases，
/// 見 scripts/suikou/release.sh。原作者的 Updater（Services/Updater.swift）在隨口一律不跑：它的更新會把隨口換回拾音。
///
/// 開發版（DEBUG）平常不啟動：自己建置的版本不該被「更新」成發佈版。要測試時用
/// `defaults write men.chung.suikou suikouFeedURL http://127.0.0.1:…/appcast.xml` 指定測試用的版本清單。
@MainActor
@Observable
final class SuikouUpdater: NSObject {
    static let shared = SuikouUpdater()

    /// 背景檢查找到、使用者還沒看過的新版本：選單的「檢查更新…」換成「安裝隨口 x.y…」
    private(set) var pendingVersion: String?

    @ObservationIgnored private var controller: SPUStandardUpdaterController?

    nonisolated static let debugFeedKey = "suikouFeedURL"

    func start() {
        guard Brand.isSuikou, controller == nil else { return }
        // 沒有公鑰（Info.plist 的 SUPublicEDKey）就不能驗證更新檔，乾脆不啟動
        guard let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String, !key.isEmpty else { return }
        #if DEBUG
        guard UserDefaults.standard.string(forKey: Self.debugFeedKey)?.isEmpty == false else { return }
        #endif
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
    }

    var isEnabled: Bool { controller != nil }

    var automaticallyChecks: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    var lastChecked: Date? { controller?.updater.lastUpdateCheckDate }

    func checkForUpdates() {
        // 只在選單列的時候沒有 Dock 圖示，不先叫到前面的話更新視窗會開在其他 App 後面
        NSApp.activate()
        controller?.checkForUpdates(nil)
    }

    static var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return MeetingLanguage.ui(zh: "\(version)（\(build)）", en: "\(version) (\(build))")
    }

    static var menuTitle: String {
        if let version = shared.pendingVersion {
            return MeetingLanguage.ui(zh: "安裝隨口 \(version)…", en: "Install Suikou \(version)…")
        }
        return MeetingLanguage.ui(zh: "檢查更新…", en: "Check for Updates…")
    }
}

extension SuikouUpdater: SPUUpdaterDelegate {
    /// DEBUG 才看測試用的版本清單；正式版照 Info.plist 的 SUFeedURL
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        #if DEBUG
        return UserDefaults.standard.string(forKey: SuikouUpdater.debugFeedKey)
        #else
        return nil
        #endif
    }
}

// Sparkle 在主執行緒呼叫這些方法
extension SuikouUpdater: SPUStandardUserDriverDelegate {
    /// 背景檢查找到新版時不搶焦點：更新視窗不跳到最前面，選單改成「安裝隨口 x.y…」
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        guard !state.userInitiated else { return }
        let version = update.displayVersionString
        MainActor.assumeIsolated { self.pendingVersion = version }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated { self.pendingVersion = nil }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { self.pendingVersion = nil }
    }
}

/// 設定 →「檢查與更新」最上面那一段（隨口版）：目前版本、自動檢查開關、檢查更新
struct SuikouUpdateSection: View {
    @State private var autoCheck = SuikouUpdater.shared.automaticallyChecks
    private let updater = SuikouUpdater.shared

    var body: some View {
        Section(MeetingLanguage.ui(zh: "更新", en: "Updates")) {
            LabeledContent(MeetingLanguage.ui(zh: "目前版本", en: "Current version"), value: SuikouUpdater.versionText)
            if updater.isEnabled {
                Toggle(MeetingLanguage.ui(zh: "自動檢查更新", en: "Check for updates automatically"), isOn: $autoCheck)
                    .onChange(of: autoCheck) { _, on in updater.automaticallyChecks = on }
                HStack {
                    Button(SuikouUpdater.menuTitle) { updater.checkForUpdates() }
                    if let last = updater.lastChecked {
                        Text(MeetingLanguage.ui(zh: "上次檢查：\(last.formatted(date: .abbreviated, time: .shortened))",
                                                en: "Last checked: \(last.formatted(date: .abbreviated, time: .shortened))"))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Text(MeetingLanguage.ui(zh: "有新版時隨口會詢問，同意後自動下載、驗證並重新打開，會議資料都會保留。",
                                        en: "When a new version is out, Suikou asks first, then downloads, verifies and relaunches. Your meetings are kept."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(MeetingLanguage.ui(zh: "自己建置的開發版不會檢查更新。", en: "Development builds don't check for updates."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
