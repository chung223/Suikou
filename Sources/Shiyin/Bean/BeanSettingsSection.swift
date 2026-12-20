import SwiftUI

/// 設定 → 錄音裡的「錄音豆」（docs/dictation.md §14）。預設關閉；打開才會用藍牙（第一次會問藍牙權限）
struct BeanSettingsSection: View {
    @AppStorage(BeanManager.enabledKey) private var enabled = false
    @AppStorage(BeanManager.buttonDictationKey) private var buttonDictation = true
    @AppStorage(AppSettings.inputDeviceKey) private var device = ""

    var body: some View {
        let bean = BeanManager.shared
        Section("錄音豆") {
            Toggle("使用 soundcore Work 錄音豆", isOn: Binding(get: { enabled }, set: { bean.setEnabled($0) }))
            Text("把錄音豆當成麥克風：開會、語音輸入都能用它收音。錄的檔也會留在錄音豆裡。沒連上或中途斷線時，自動改用電腦的麥克風。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if enabled {
                LabeledContent("狀態") {
                    HStack(spacing: 8) {
                        Text(bean.statusText).foregroundStyle(bean.isReady ? .primary : .secondary)
                        if case .failed = bean.state { Button("重新連線") { bean.reconnect() } }
                    }
                }
                Button(device == BeanManager.deviceUID ? "麥克風已經是錄音豆" : "把麥克風換成錄音豆") {
                    AppModel.shared.switchMicrophone(BeanManager.deviceUID)
                }
                .disabled(device == BeanManager.deviceUID)
                Toggle("按錄音豆的按鈕開始語音輸入", isOn: $buttonDictation)
                Text("按一下開始聽，再按一下把字打進目前的視窗。錄音中按不會開始語音輸入。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
