import Foundation
import os

/// 麥克風選了「錄音豆」時用的音源（docs/dictation.md §14）：錄音豆連著就收錄音豆的聲音，
/// 沒連上、中途斷了就自動改用電腦的麥克風（系統預設），並提示一次。選的不是錄音豆時，整個交給一般的麥克風。
///
/// `start()` 可能在 Recorder 的背景佇列上被呼叫：錄音豆的部分丟到主執行緒做，自己的狀態用鎖。
final class BeanMicrophoneSource: MicrophoneInput, @unchecked Sendable {
    /// 選了錄音豆、而且設定打開了，才用這個音源；其他情況照舊用 MicrophoneSource
    static func make(deviceUID: String) -> any MicrophoneInput {
        let useBean = Brand.isSuikou && UserDefaults.standard.bool(forKey: BeanManager.enabledKey)
        return useBean ? BeanMicrophoneSource(deviceUID: deviceUID) : MicrophoneSource(deviceUID: deviceUID)
    }

    private struct State {
        var uid: String
        var onSamples: (([Float]) -> Void)?
        var onInterruption: (() -> Void)?
        var usingBean = false
        var running = false
        /// 每次 start、stop 加一：錄音豆開到一半就被停掉時，開完的結果不要用
        var generation = 0
    }

    private let state: OSAllocatedUnfairLock<State>
    /// 錄音豆不能用時的退路，也是選了一般麥克風時真正收音的
    private let mic: any MicrophoneInput
    #if DEBUG
    /// 驗證用（shiyinctl bean fake）：退路也換成音檔，測「改用電腦的麥克風」時不用真的開麥克風
    nonisolated(unsafe) static var debugFallbackURL: URL?
    #endif

    init(deviceUID: String) {
        state = OSAllocatedUnfairLock(initialState: State(uid: deviceUID))
        let micUID = deviceUID == BeanManager.deviceUID ? "" : deviceUID
        #if DEBUG
        if let url = Self.debugFallbackURL { mic = FileSource(url: url, speed: 1) } else { mic = MicrophoneSource(deviceUID: micUID) }
        #else
        mic = MicrophoneSource(deviceUID: micUID)
        #endif
        mic.onSamples = { [weak self] samples in self?.deliver(samples, fromBean: false) }
        mic.onInterruption = { [weak self] in self?.state.withLock { $0.onInterruption }?() }
    }

    var onSamples: (([Float]) -> Void)? {
        get { state.withLock { $0.onSamples } }
        set { state.withLock { $0.onSamples = newValue } }
    }

    var onInterruption: (() -> Void)? {
        get { state.withLock { $0.onInterruption } }
        set { state.withLock { $0.onInterruption = newValue } }
    }

    var deviceUID: String {
        get { state.withLock { $0.uid } }
        set {
            state.withLock { $0.uid = newValue }
            mic.deviceUID = newValue == BeanManager.deviceUID ? "" : newValue
        }
    }

    var current: AudioDevices.Device? {
        if state.withLock({ $0.usingBean }) {
            return AudioDevices.Device(uid: BeanManager.deviceUID, name: MeetingLanguage.ui(zh: "錄音豆", en: "Recorder"))
        }
        return mic.current
    }

    var isUsingBean: Bool { state.withLock { $0.usingBean } }

    func start() throws {
        let (wantsBean, generation) = state.withLock { s -> (Bool, Int) in
            s.generation += 1
            s.running = true
            s.usingBean = false
            return (s.uid == BeanManager.deviceUID, s.generation)
        }
        guard wantsBean else {
            try mic.start()
            return
        }
        // 先假設錄音豆會成功（current 顯示錄音豆）；開不起來再改用電腦的麥克風
        state.withLock { $0.usingBean = true }
        Task { @MainActor [weak self] in
            let bean = BeanManager.shared
            guard bean.isReady else {
                self?.fallBack(generation, reason: bean.statusText)
                return
            }
            let opened = await bean.openStream(
                onSamples: { [weak self] samples in self?.deliver(samples, fromBean: true) },
                onLost: { [weak self] in self?.fallBack(generation, reason: MeetingLanguage.ui(zh: "錄音豆斷線了", en: "the recorder disconnected")) })
            guard let self else { if opened { bean.closeStream() }; return }
            let stillWanted = self.state.withLock { $0.running && $0.generation == generation }
            if !stillWanted {
                if opened { bean.closeStream() }
            } else if !opened {
                self.fallBack(generation, reason: MeetingLanguage.ui(zh: "錄音豆沒有開始錄音", en: "the recorder didn't start"))
            }
        }
    }

    func stop() {
        let wasBean = state.withLock { s -> Bool in
            s.generation += 1
            s.running = false
            defer { s.usingBean = false }
            return s.usingBean
        }
        mic.stop()
        if wasBean {
            Task { @MainActor in BeanManager.shared.closeStream() }
        }
    }

    private func deliver(_ samples: [Float], fromBean: Bool) {
        let handler = state.withLock { s -> (([Float]) -> Void)? in
            guard s.running, s.usingBean == fromBean else { return nil }
            return s.onSamples
        }
        handler?(samples)
    }

    /// 錄音豆用不了：改用電腦的麥克風（系統預設），提示一次
    @MainActor
    private func fallBack(_ generation: Int, reason: String) {
        let switching = state.withLock { s -> Bool in
            guard s.running, s.generation == generation, s.usingBean else { return false }
            s.usingBean = false
            return true
        }
        guard switching else { return }
        do {
            try mic.start()
        } catch {
            state.withLock { $0.onInterruption }?()
        }
        BeanManager.notice(MeetingLanguage.ui(zh: "改用電腦的麥克風（\(reason)）", en: "Using the Mac's microphone (\(reason))"))
    }
}
