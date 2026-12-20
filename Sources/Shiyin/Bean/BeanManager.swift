import AVFoundation
import CoreBluetooth
import Foundation
import Observation
import OpenBeanKit
import os

private let beanLog = Logger(subsystem: "men.chung.suikou", category: "bean")

/// 錄音豆（soundcore Work D3200，docs/dictation.md §14）：藍牙連線、即時收音、按鈕事件。
/// 連線、解密、Opus 解碼用 OpenBeanKit（Sources/OpenBeanKit，Apache-2.0）；連線流程照 beanmic 的 BeanController。
///
/// 錄音豆是額外支援：設定「使用錄音豆」預設關閉，關著的時候不建藍牙物件，沒有錄音豆的人不會被問藍牙權限。
/// 錄音豆只有「在錄音」的時候才會送聲音：開始收音＝叫它開始錄、對那個檔開即時串流；結束＝停串流、叫它停錄音。
/// 錄的檔會留在錄音豆裡（不刪），之後可以用 soundcore App 拿。
@MainActor
@Observable
final class BeanManager {
    static let shared = BeanManager()

    /// 麥克風選單裡錄音豆的代號（存在 inputDeviceUID）
    nonisolated static let deviceUID = "suikou.bean"
    nonisolated static let enabledKey = "beanEnabled"
    nonisolated static let buttonDictationKey = "beanButtonDictation"
    private static let lastDeviceKey = "beanLastDevice"
    /// beanmic 實測錄音豆的音量偏小，送出前放大 2 倍（實機測試時再調）
    nonisolated static let gain: Float = 2

    enum State: Equatable {
        case off, searching, connecting, ready
        case failed(String)
    }

    private(set) var state: State = .off
    private(set) var deviceName = "soundcore Work"
    private(set) var battery: Int?
    private(set) var charging = false
    private(set) var streaming = false

    var isEnabled: Bool { Brand.isSuikou && UserDefaults.standard.bool(forKey: Self.enabledKey) }
    var isReady: Bool { state == .ready }
    var buttonDictation: Bool { UserDefaults.standard.object(forKey: Self.buttonDictationKey) as? Bool ?? true }

    var displayName: String { MeetingLanguage.ui(zh: "錄音豆", en: "Recorder") }

    /// 選單、設定頁顯示的狀態
    var statusText: String {
        switch state {
        case .off: return MeetingLanguage.ui(zh: "沒有打開", en: "Off")
        case .searching: return MeetingLanguage.ui(zh: "找錄音豆中…", en: "Looking for the recorder…")
        case .connecting: return MeetingLanguage.ui(zh: "連線中…", en: "Connecting…")
        case .ready:
            var text = MeetingLanguage.ui(zh: "已連上 \(deviceName)", en: "Connected to \(deviceName)")
            if let battery { text += MeetingLanguage.ui(zh: "，電量 \(battery)%", en: ", battery \(battery)%") }
            if charging { text += MeetingLanguage.ui(zh: "（充電中）", en: " (charging)") }
            return text
        case .failed(let message): return MeetingLanguage.ui(zh: "連不上：\(message)", en: "Can't connect: \(message)")
        }
    }

    @ObservationIgnored private var link: Link?
    @ObservationIgnored private var session: D3200Session?
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var stream: RealtimeStream?
    @ObservationIgnored private var pipe: BeanStreamPipe?
    @ObservationIgnored private var onLost: (() -> Void)?
    /// 錄音豆現在在錄音（不管是誰叫它錄的）
    @ObservationIgnored private var deviceRecording = false
    /// 錄音豆最近一次「開始錄音」的檔案編號
    @ObservationIgnored private var lastStartedFileId: UInt32?
    /// 我們自己叫它開始錄：這次的「開始錄音」事件不是按鈕
    @ObservationIgnored private var expectingOwnStart = false
    /// 這次語音輸入是按錄音豆的按鈕開始的：再按一次（停止錄音事件）就結束
    @ObservationIgnored private(set) var dictationFromButton = false
    /// 每開、關一次串流加一：開到一半被關掉時，開完要自己收掉
    @ObservationIgnored private var streamGeneration = 0
    #if DEBUG
    /// 測試用的假錄音豆（shiyinctl bean fake <音檔>）：用音檔代替藍牙的聲音
    @ObservationIgnored var fakeURL: URL?
    @ObservationIgnored private var fakeSource: FileSource?
    #endif

    // MARK: 開關

    /// App 啟動時：設定打開了才連
    func startIfEnabled() {
        if isEnabled { start() }
    }

    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on { start() } else { shutdown() }
    }

    func reconnect() {
        guard isEnabled else { return }
        shutdown(keepEnabled: true)
        start()
    }

    private func start() {
        guard isEnabled, connectTask == nil else { return }
        #if DEBUG
        if fakeURL != nil {
            deviceName = "測試用錄音豆"
            battery = 80
            state = .ready
            return
        }
        #endif
        if link == nil {
            let newLink = Link()   // 這一行才會建 CBCentralManager（第一次會問藍牙權限）
            Self.wire(newLink)
            link = newLink
        }
        connectTask = Task { [weak self] in
            var backoff: UInt64 = 2
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    try await self.connectOnce()
                    self.connectTask = nil
                    return
                } catch {
                    if Task.isCancelled { return }
                    self.state = .failed(Self.describe(error))
                    beanLog.info("connect failed, retry in \(backoff)s: \(String(describing: error), privacy: .public)")
                    try? await Task.sleep(for: .seconds(Double(backoff)))
                    backoff = min(backoff * 2, 15)
                }
            }
        }
    }

    private func shutdown(keepEnabled: Bool = false) {
        connectTask?.cancel()
        connectTask = nil
        streamLost()
        stream = nil
        session = nil
        link?.dropConnection()
        if !keepEnabled { link = nil }
        state = .off
        battery = nil
        deviceRecording = false
        #if DEBUG
        if fakeURL != nil, keepEnabled { state = .ready }
        #endif
    }

    /// Link 的回呼在藍牙佇列上：在非主執行緒的地方建閉包，不帶主執行緒的隔離（Swift 6 會在背景呼叫時中止）
    nonisolated private static func wire(_ link: Link) {
        link.sync {
            link.logHandler = { message in beanLog.debug("BLE \(message, privacy: .public)") }
            link.onDisconnect = { Task { @MainActor in BeanManager.shared.handleDisconnect() } }
        }
    }

    nonisolated private static func observe(_ session: D3200Session) {
        session.observeEvents { event in Task { @MainActor in BeanManager.shared.handle(event) } }
    }

    nonisolated private static func describe(_ error: Error) -> String {
        if let error = error as? LinkError { return error.description }
        return error.localizedDescription
    }

    // MARK: 連線（照 beanmic 的順序：系統已連著的 → 上次那顆 → 掃描）

    private func connectOnce() async throws {
        guard let link else { throw LinkError.missing("藍牙") }
        state = .searching
        try await link.waitPoweredOn()
        var target = link.retrieveConnected().first
        if target == nil, let saved = UserDefaults.standard.string(forKey: Self.lastDeviceKey),
           let uuid = UUID(uuidString: saved), let peripheral = link.retrieve(uuid) {
            state = .connecting
            do {
                try await link.connect(peripheral, timeout: 6, scanAssist: true)
                target = peripheral
            } catch {
                beanLog.info("last device didn't connect, scanning")
            }
        }
        if target == nil {
            let found = await link.scan(seconds: 6)
            guard let chosen = found.first(where: \.serviceMatch) else {
                throw LinkError.missing(MeetingLanguage.ui(zh: "找不到錄音豆（從充電盒拿出來，或按一下按鈕叫醒它）",
                                                           en: "no recorder found (take it out of the case or press its button)"))
            }
            if !chosen.name.isEmpty { deviceName = chosen.name }
            target = chosen.peripheral
        }
        guard let peripheral = target else { throw LinkError.missing("錄音豆") }
        if !link.sync({ link.isConnected }) {
            state = .connecting
            try await link.connect(peripheral, timeout: 15, scanAssist: true)
        }
        _ = await link.waitForWriteLimit(timeout: 2)
        if let name = peripheral.name, !name.isEmpty { deviceName = name }
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.lastDeviceKey)

        let newSession = D3200Session(link: link)
        try await newSession.handshake()
        let info = try? await newSession.deviceInfo()
        if let info { apply(info) }
        deviceRecording = info?.recording ?? false
        Self.observe(newSession)
        session = newSession
        state = .ready
        beanLog.info("bean ready, recording=\(self.deviceRecording)")
    }

    private func apply(_ info: DeviceInfo) {
        if let value = info.micBattery { battery = value }
        charging = info.micCharging
    }

    private func handleDisconnect() {
        // 自己關掉的（shutdown、reconnect）不算：那時 session 已經清掉了；連線中途斷掉由 connectOnce 的重試處理
        guard session != nil else { return }
        beanLog.info("bean disconnected")
        session = nil
        deviceRecording = false
        streamLost()
        guard isEnabled else { return }
        state = .searching
        connectTask?.cancel()
        connectTask = nil
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.start()
        }
    }

    // MARK: 錄音豆的事件（按鈕、電量）

    private func handle(_ event: DeviceEvent) {
        switch event {
        case let .battery(recorder, _):
            if let recorder { battery = recorder }
        case let .charging(recorder, _):
            charging = recorder
        case let .recordingStarted(fileId):
            lastStartedFileId = fileId
            deviceRecording = true
            guard !expectingOwnStart else { return }
            buttonPressed(started: true)
        case .recordingStopped:
            deviceRecording = false
            buttonPressed(started: false)
        }
    }

    /// 按了錄音豆上的按鈕：開始錄音 → 語音輸入開始聽；再按一次（停止錄音）→ 結束
    func buttonPressed(started: Bool) {
        let dictation = DictationController.shared
        if started {
            guard pipe == nil, buttonDictation, dictation.phase == .idle, !AppModel.shared.recorder.isRecording else { return }
            dictationFromButton = true
            dictation.startFromBean()
            if dictation.phase == .idle { dictationFromButton = false }
        } else if dictationFromButton {
            dictationFromButton = false
            if dictation.phase == .listening { dictation.stop() }
        } else if pipe != nil {
            // 開會用錄音豆收音時，有人按了按鈕停錄：串流斷了，改用電腦的麥克風
            streamLost()
        }
    }

    // MARK: 即時串流

    /// 開始收音：叫錄音豆開始錄（按鈕已經開始的就直接接），對那個檔開即時串流。
    /// onSamples 在藍牙佇列上收到 16 kHz 單聲道；onLost（主執行緒）是串流斷了、錄音豆停了或斷線
    func openStream(onSamples: @escaping @Sendable ([Float]) -> Void, onLost: @escaping () -> Void) async -> Bool {
        guard pipe == nil else { return false }
        streamGeneration += 1
        let generation = streamGeneration
        let newPipe = BeanStreamPipe(onSamples: onSamples)
        pipe = newPipe
        self.onLost = onLost
        #if DEBUG
        if let fakeURL {
            let source = FileSource(url: fakeURL, speed: 1)
            source.onSamples = { samples in onSamples(samples) }
            try? source.start()
            fakeSource = source
            deviceRecording = true
            streaming = true
            return true
        }
        #endif
        guard let session else { pipe = nil; self.onLost = nil; return false }
        do {
            var fileId: UInt32?
            if deviceRecording {
                fileId = lastStartedFileId
                if fileId == nil { fileId = try await session.listFiles().first?.id }
            } else {
                expectingOwnStart = true
                lastStartedFileId = nil
                defer { expectingOwnStart = false }
                try await session.startRecording()
                deviceRecording = true
                // 錄音豆通常 0.1～0.4 秒內送「開始錄音」事件（帶檔案編號）；沒等到就拿最新的檔
                for _ in 0..<12 where lastStartedFileId == nil {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                fileId = lastStartedFileId
                if fileId == nil { fileId = try await session.listFiles().first?.id }
            }
            guard generation == streamGeneration else {
                // 開到一半已經被關掉了
                stopDeviceRecording(session)
                return false
            }
            guard let fileId else { throw LinkError.missing("錄音檔") }
            stream = try Self.realtime(session, fileId: fileId, pipe: newPipe)
            streaming = true
            startWatchdog()
            beanLog.info("bean stream open, file \(fileId)")
            return true
        } catch {
            beanLog.error("open stream failed: \(String(describing: error), privacy: .public)")
            if generation == streamGeneration {
                pipe = nil
                self.onLost = nil
            }
            return false
        }
    }

    nonisolated private static func realtime(_ session: D3200Session, fileId: UInt32, pipe: BeanStreamPipe) throws -> RealtimeStream {
        try session.startRealtime(fileId: fileId, discardFrames: true) { _, frame in pipe.handle(frame) }
    }

    /// 結束收音：停串流；錄音豆還在錄就叫它停（檔案留在錄音豆裡）
    func closeStream() {
        streamGeneration += 1
        watchdog?.cancel()
        watchdog = nil
        stream?.stop()
        stream = nil
        pipe = nil
        onLost = nil
        streaming = false
        dictationFromButton = false
        #if DEBUG
        if let fakeSource {
            fakeSource.stop()
            self.fakeSource = nil
            deviceRecording = false
            return
        }
        #endif
        if deviceRecording, let session { stopDeviceRecording(session) }
    }

    private func stopDeviceRecording(_ session: D3200Session) {
        deviceRecording = false
        Task {
            // 照 beanmic：先暫停再結束，錄音豆才會把檔案收好
            _ = try? await session.pauseRecording()
            _ = try? await session.stopRecording(fileDoneTimeout: 2.5)
        }
    }

    /// 串流斷了：收掉、通知用的人（改用電腦的麥克風）
    func streamLost() {
        let lost = onLost
        guard pipe != nil || lost != nil else { return }
        closeStream()
        lost?()
    }

    /// 超過 3.5 秒沒收到聲音：問錄音豆還在不在錄，在錄就重開串流（可能換了新檔），停了或沒回應就算斷了（照 beanmic 的看門狗）
    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, let pipe = self.pipe else { return }
                guard Date().timeIntervalSince(pipe.lastFrameAt) >= 3.5 else { continue }
                guard let session = self.session, let info = try? await session.deviceInfo() else {
                    beanLog.info("watchdog: no answer, reconnecting")
                    self.streamLost()
                    self.reconnect()
                    return
                }
                self.apply(info)
                guard info.recording == true, let fileId = try? await session.listFiles().first?.id, self.pipe === pipe else {
                    beanLog.info("watchdog: recorder stopped")
                    self.deviceRecording = false
                    self.streamLost()
                    return
                }
                beanLog.info("watchdog: reopening stream, file \(fileId)")
                self.stream?.stop()
                pipe.touch()
                self.stream = try? Self.realtime(session, fileId: fileId, pipe: pipe)
            }
        }
    }

    /// 錄音豆相關的提示：語音輸入中顯示在提示框，其他時候顯示在主視窗的提示列
    static func notice(_ message: String) {
        beanLog.info("notice: \(message, privacy: .public)")
        if DictationController.shared.phase != .idle {
            DictationController.shared.showNotice(message)
        } else {
            AppModel.shared.noticeMessage = message
        }
        #if DEBUG
        shared.lastNotice = message
        #endif
    }

    // MARK: 驗證用

    #if DEBUG
    @ObservationIgnored var lastNotice: String?

    var debugState: [String: Any] {
        ["enabled": isEnabled, "state": statusText, "ready": isReady, "streaming": streaming,
         "deviceRecording": deviceRecording, "dictationFromButton": dictationFromButton, "fake": fakeURL?.path ?? "", "notice": lastNotice ?? ""]
    }

    /// shiyinctl bean …（沒有實機時驗證用）：
    /// - bean state <輸出.json>：狀態
    /// - bean fake <音檔>｜off：假錄音豆（音檔當錄音豆的聲音；要先打開「使用錄音豆」）
    /// - bean button start｜stop：假裝按了錄音豆的按鈕（開始錄音、停止錄音事件）
    /// - bean sink <輸出.json>：下一次語音輸入（快捷鍵也算）的結果寫進檔案、不打字
    /// - bean lost：假裝錄音豆斷線（串流斷掉，錄音要改用電腦的麥克風）
    static func debugHandle(_ args: [String]) {
        let bean = BeanManager.shared
        switch args.count > 1 ? args[1] : "" {
        case "state":
            guard args.count > 2, let data = try? JSONSerialization.data(withJSONObject: bean.debugState, options: [.prettyPrinted, .sortedKeys]) else { return }
            try? data.write(to: URL(fileURLWithPath: args[2]))
        case "fake":   // bean fake <音檔>｜off [電腦麥克風的音檔]
            let path = args.count > 2 ? args[2] : "off"
            BeanMicrophoneSource.debugFallbackURL = args.count > 3 ? URL(fileURLWithPath: args[3]) : nil
            bean.debugFake(path == "off" ? nil : URL(fileURLWithPath: path))
        case "button":
            // bean button start <輸出.json>：結果寫進檔案、不打字（驗證時不會貼進別的視窗）
            let started = args.count > 2 && args[2] == "start"
            if started, args.count > 3 {
                let out = args[3]
                DictationController.shared.resultSink = { result in
                    let data = try? JSONSerialization.data(withJSONObject: ["result": result, "notice": bean.lastNotice ?? ""], options: [.prettyPrinted])
                    try? data?.write(to: URL(fileURLWithPath: out))
                    DictationController.shared.resultSink = nil
                }
            }
            if bean.fakeURL != nil { bean.deviceRecording = started }
            bean.buttonPressed(started: started)
        case "sink":   // bean sink <輸出.json>：下一次語音輸入的結果寫進檔案、不打字
            guard args.count > 2 else { return }
            let out = args[2]
            DictationController.shared.resultSink = { result in
                let data = try? JSONSerialization.data(withJSONObject: ["result": result, "notice": bean.lastNotice ?? ""], options: [.prettyPrinted])
                try? data?.write(to: URL(fileURLWithPath: out))
                DictationController.shared.resultSink = nil
            }
        case "lost":
            bean.streamLost()
        default:
            break
        }
    }

    func debugFake(_ url: URL?) {
        shutdown(keepEnabled: true)
        fakeURL = url
        if url == nil { state = .off }
        start()
    }
    #endif
}

/// 藍牙佇列上的解碼：Opus → 48 kHz → 16 kHz 單聲道。單一幀壞了就重建解碼器，不讓整條串流變成靜音（照 beanmic）
final class BeanStreamPipe: @unchecked Sendable {
    private let lock = NSLock()
    private var decoder: OpusDecoder? = try? OpusDecoder()
    private let converter = StreamConverter()
    private var errors = 0
    private var last = Date()
    private let onSamples: @Sendable ([Float]) -> Void

    init(onSamples: @escaping @Sendable ([Float]) -> Void) {
        self.onSamples = onSamples
    }

    var lastFrameAt: Date { lock.withLock { last } }
    func touch() { lock.withLock { last = Date() } }

    func handle(_ frame: [UInt8]) {
        guard let samples = lock.withLock({ decode(frame) }), !samples.isEmpty else { return }
        onSamples(samples)
    }

    private func decode(_ frame: [UInt8]) -> [Float]? {
        last = Date()
        guard let decoder, let pcm = try? decoder.decode(frame) else {
            errors += 1
            if errors == 1 || errors % 25 == 0 { decoder = try? OpusDecoder() }
            return nil
        }
        errors = 0
        if let data = pcm.floatChannelData {
            for i in 0..<Int(pcm.frameLength) { data[0][i] = max(-1, min(1, data[0][i] * BeanManager.gain)) }
        }
        return converter.convert(pcm)
    }
}
