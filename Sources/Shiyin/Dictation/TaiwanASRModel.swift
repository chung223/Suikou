import CryptoKit
import Foundation
import Observation

/// 台灣版辨識模型裝在哪、要不要用（docs/dictation.md §4）
///
/// 模型還不公開發佈（tw-asr 的訓練資料授權沒查完），隨口的原始碼又是公開的，所以不寫下載網址。兩種裝法：
/// - 這台設了模型清單網址（UserDefaults `dictationTaiwanCatalog`，只存在這台，見 TaiwanASRUpdate.swift）：
///   從清單下載，之後自動跟著更新。
/// - 沒設：設定裡「匯入模型…」，選 tw-asr 做好的資料夾或它的 zip（例如 iCloud「貼貼模型/貼貼語音模型第三輪8位元.zip」）。
/// 匯入時檢查：三個必要的檔都在、ready.json 的 guardRevision ≥ 2（前處理修過 Mac 長句算錯）、
/// manifest.sha256 列的每個檔核對一致、真的載入得起來；全部過了才換上，舊的那份才刪。
/// 裝在 <資料夾>/models/taiwan-asr/current，旁邊 info.json 記名稱、大小、匯入時間。
@MainActor
@Observable
final class TaiwanASRModel {
    static let shared = TaiwanASRModel()

    struct Info: Codable, Equatable {
        /// 清單裡的版本代號（例如 tw-r3）；匯入的沒有
        var id: String?
        var name: String
        var bytes: Int64
        var imported: Date
        var manifest: String
    }

    enum Phase: Equatable { case idle, importing, checking, downloading(Double), failed(String) }

    var info: Info?
    var phase: Phase = .idle
    /// 最近一次檢查清單的結果：已經是最新版
    var upToDate = false
    @ObservationIgnored var updateTask: Task<Void, Never>?
    @ObservationIgnored var autoTask: Task<Void, Never>?

    var isBusy: Bool {
        switch phase {
        case .importing, .checking, .downloading: true
        default: false
        }
    }

    nonisolated static var root: URL { Paths.modelsDir.appendingPathComponent("taiwan-asr", isDirectory: true) }
    nonisolated static var installedDirectory: URL { root.appendingPathComponent("current", isDirectory: true) }
    nonisolated private static var infoFile: URL { root.appendingPathComponent("info.json") }

    nonisolated static let requiredFiles = ["SenseVoicePreprocessor.mlmodelc/coremldata.bin", "SenseVoiceSmall.mlmodelc/coremldata.bin", "vocab.json"]
    nonisolated static let minimumGuardRevision = 2

    init() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: Self.infoFile), let info = try? decoder.decode(Info.self, from: data),
           Self.requiredFiles.allSatisfy({ FileManager.default.fileExists(atPath: Self.installedDirectory.appendingPathComponent($0).path) }) {
            self.info = info
        }
    }

    #if DEBUG
    /// 驗證用（dictatemodel）：直接用這個資料夾；debugForceSystem 強制系統辨識
    static var debugDirectory: URL?
    static var debugForceSystem = false
    #endif

    /// 這次語音輸入要用的模型資料夾；nil＝用系統辨識
    static var activeDirectory: URL? { directory(when: DictationSettings.taiwanModel) }

    /// 開關打開、而且裝了模型才有
    static func directory(when on: Bool) -> URL? {
        #if DEBUG
        if debugForceSystem { return nil }
        if let debugDirectory { return debugDirectory }
        #endif
        guard on, shared.info != nil else { return nil }
        return installedDirectory
    }

    // MARK: 匯入、移除

    func importModel(from url: URL) {
        guard !isBusy else { return }
        phase = .importing
        upToDate = false
        Task {
            do {
                let info = try await Task.detached(priority: .userInitiated) { try Self.install(from: url) }.value
                await TaiwanASR.shared.unload()
                self.info = info
                phase = .idle
                UserDefaults.standard.set(true, forKey: DictationSettings.taiwanModelKey)
            } catch {
                phase = .failed((error as? ImportError)?.message ?? error.localizedDescription)
            }
        }
    }

    func remove() {
        updateTask?.cancel()
        Task { await TaiwanASR.shared.unload() }
        try? FileManager.default.removeItem(at: Self.root)
        info = nil
        phase = .idle
        upToDate = false
    }

    struct ImportError: Error {
        let message: String
    }

    /// 解壓（zip）→ 找模型資料夾 → 檢查、核對、試載入 → 換上。在背景執行緒跑
    nonisolated static func install(from url: URL) throws -> Info {
        let fm = FileManager.default
        let staging = root.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        var source = url
        if url.pathExtension.lowercased() == "zip" {
            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            unzip.arguments = ["-x", "-k", url.path, staging.appendingPathComponent("unzipped").path]
            try unzip.run()
            unzip.waitUntilExit()
            guard unzip.terminationStatus == 0 else {
                throw ImportError(message: zh("解壓縮失敗，檔案可能還沒從 iCloud 下載完。", "Couldn't unzip the file. It may still be downloading from iCloud."))
            }
            source = staging.appendingPathComponent("unzipped")
        }
        guard let folder = findModelFolder(in: source) else {
            throw ImportError(message: zh("裡面找不到辨識模型（要有 SenseVoiceSmall.mlmodelc）。", "No speech model found (SenseVoiceSmall.mlmodelc is missing)."))
        }
        return try installFolder(folder, name: url.deletingPathExtension().lastPathComponent, id: nil, staging: staging, move: false)
    }

    /// 檢查、核對 → 放進暫存（move：下載來的直接搬，匯入的複製）→ 試載入 → 換上、寫 info.json
    nonisolated static func installFolder(_ folder: URL, name: String, id: String?, staging: URL, move: Bool) throws -> Info {
        let fm = FileManager.default
        let manifest = try verify(folder)
        let candidate = staging.appendingPathComponent("model", isDirectory: true)
        if move { try fm.moveItem(at: folder, to: candidate) } else { try fm.copyItem(at: folder, to: candidate) }
        do {
            _ = try TaiwanASR.load(candidate)
        } catch {
            throw ImportError(message: zh("模型載入失敗：\(error.localizedDescription)", "The model failed to load: \(error.localizedDescription)"))
        }
        try? fm.removeItem(at: installedDirectory)
        try fm.moveItem(at: candidate, to: installedDirectory)

        let files = fm.enumerator(at: installedDirectory, includingPropertiesForKeys: [.fileSizeKey])?.allObjects as? [URL] ?? []
        let bytes = files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        let info = Info(id: id, name: name, bytes: bytes, imported: .now, manifest: manifest)
        saveInfo(info)
        return info
    }

    nonisolated static func saveInfo(_ info: Info?) {
        guard let info else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(info).write(to: infoFile, options: .atomic)
    }

    /// 找含 SenseVoiceSmall.mlmodelc 的資料夾（zip 裡多半包一層），最多往下找三層
    nonisolated static func findModelFolder(in url: URL, depth: Int = 0) -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.appendingPathComponent("SenseVoiceSmall.mlmodelc").path) { return url }
        guard depth < 3, let children = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey]) else { return nil }
        for child in children.sorted(by: { $0.path < $1.path })
        where (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            && !child.lastPathComponent.hasPrefix(".") && !child.lastPathComponent.hasPrefix("__MACOSX") {
            if let found = findModelFolder(in: child, depth: depth + 1) { return found }
        }
        return nil
    }

    /// 必要的檔、ready.json、manifest.sha256 逐檔核對。回傳 manifest 本身的 sha256（當版本代號）
    nonisolated static func verify(_ folder: URL) throws -> String {
        let fm = FileManager.default
        for file in requiredFiles where !fm.fileExists(atPath: folder.appendingPathComponent(file).path) {
            throw ImportError(message: zh("模型少了 \(file)。", "The model is missing \(file)."))
        }
        struct Ready: Decodable { var guardRevision: Int? }
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("ready.json")),
              let ready = try? JSONDecoder().decode(Ready.self, from: data),
              (ready.guardRevision ?? 0) >= minimumGuardRevision else {
            throw ImportError(message: zh("這份模型沒處理過（ready.json 不對），在 Mac 上長句會辨識錯，請用 tw-asr 做好的那份。",
                                          "This model hasn't been prepared (bad ready.json) and would fail on long sentences on a Mac."))
        }
        let manifestURL = folder.appendingPathComponent("manifest.sha256")
        guard let manifest = try? String(contentsOf: manifestURL, encoding: .utf8) else {
            throw ImportError(message: zh("模型少了 manifest.sha256，沒辦法核對。", "The model is missing manifest.sha256."))
        }
        var listed = 0
        for line in manifest.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            let path = parts[1]
            guard !path.hasPrefix("/"), !path.split(separator: "/").contains(".."),
                  (try? sha256(folder.appendingPathComponent(path))) == parts[0].lowercased() else {
                throw ImportError(message: zh("模型的 \(path) 核對不一致，檔案可能壞了或沒下載完。", "\(path) doesn't match its checksum."))
            }
            listed += 1
        }
        guard listed >= requiredFiles.count else {
            throw ImportError(message: zh("manifest.sha256 的內容不對。", "manifest.sha256 is invalid."))
        }
        return try sha256(manifestURL)
    }

    nonisolated static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func zh(_ zh: String, _ en: String) -> String {
        Locale.preferredLanguages.first?.hasPrefix("zh") == false ? en : zh
    }
}
