import Foundation
import os

private let updateLog = Logger(subsystem: "men.chung.suikou", category: "taiwan-asr")

/// 台灣版辨識模型從清單下載、自動更新（docs/dictation.md §4）
///
/// 清單是 tw-asr `scripts/publish-model.py` 發佈的 `asr-models.plist`（Yoin 也讀同一份，格式見 Yoin 的
/// ASRModelCatalog）。清單網址**不寫在原始碼**（模型還不公開，隨口原始碼與安裝檔都公開），存在這台的
/// UserDefaults `dictationTaiwanCatalog`；沒設就只能匯入。每個檔放在清單旁邊的 `blobs/<sha256>.bin`，
/// 大檔切成幾塊（parts）。
///
/// - 什麼時候檢查：語音輸入與「用台灣版辨識模型」都開著、已經裝了模型，App 開著時每 12 小時一次
///   （開 App 時距上次超過 12 小時就馬上看）；設定頁「檢查更新」隨時。
/// - 下載：跟目前這版 sha256 一樣的檔直接複製（新版多半只換權重），其他的下載；每一塊、每個檔都核對大小與 sha256。
///   下載中斷，已核對好的檔留在 download-<id>，下次接著抓。
/// - 換上：補上 manifest.sha256 與 ready.json，再走跟匯入同一條（逐檔核對、試載入、成功才換掉舊的）。
/// - 只送一般的 GET，不帶任何使用者資料。
extension TaiwanASRModel {
    nonisolated static let catalogKey = "dictationTaiwanCatalog"
    nonisolated static let lastCheckKey = "dictationTaiwanLastCheck"
    nonisolated static let checkInterval: TimeInterval = 12 * 3600

    /// 這台設的清單網址（只認 https）
    nonisolated static var catalogURL: URL? {
        guard let text = UserDefaults.standard.string(forKey: catalogKey), let url = URL(string: text),
              url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    /// 語音輸入或開會的即時逐字稿有在用台灣版
    static var inUse: Bool {
        (DictationSettings.enabled && DictationSettings.taiwanModel) || (AppSettings.liveTranscription && TaiwanLive.enabled)
    }

    /// App 開著時每小時看一次要不要檢查（App 打開時呼叫，重複呼叫沒關係）
    func startAutoUpdate() {
        guard autoTask == nil else { return }
        autoTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.checkIfDue()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    private func checkIfDue() {
        guard Self.catalogURL != nil, info != nil, Self.inUse, !isBusy else { return }
        let last = UserDefaults.standard.double(forKey: Self.lastCheckKey)
        guard Date().timeIntervalSince1970 - last >= Self.checkInterval else { return }
        checkForUpdate(manual: false)
    }

    /// 看清單、有新版就下載換上。manual＝使用者按的（失敗一定顯示；自動的連不上就安靜地等下次）
    func checkForUpdate(manual: Bool) {
        guard let catalog = Self.catalogURL, !isBusy else { return }
        phase = .checking
        upToDate = false
        let firstInstall = info == nil
        updateTask = Task { [weak self] in
            do {
                let entry = try await Self.fetchLatest(catalog)
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)
                guard let self else { return }
                if Self.installedFiles() == entry.fileMap {
                    updateLog.info("check: \(entry.id, privacy: .public) already installed")
                    if self.info?.id != entry.id { self.info?.id = entry.id; self.info?.name = entry.name; Self.saveInfo(self.info) }
                    self.phase = .idle
                    self.upToDate = true
                    return
                }
                updateLog.info("download start: \(entry.id, privacy: .public)")
                self.phase = .downloading(0)
                let info = try await Self.download(entry, base: catalog.deletingLastPathComponent()) { fraction in
                    Task { @MainActor [weak self] in
                        guard let self, case .downloading(let shown) = self.phase, fraction - shown >= 0.01 || fraction >= 1 else { return }
                        self.phase = .downloading(fraction)
                    }
                }
                await TaiwanASR.shared.unload()
                self.info = info
                self.phase = .idle
                self.upToDate = true
                if firstInstall { UserDefaults.standard.set(true, forKey: DictationSettings.taiwanModelKey) }
                updateLog.info("installed: \(entry.id, privacy: .public)")
            } catch is CancellationError {
                self?.phase = .idle
            } catch {
                let message = Self.message(for: error)
                updateLog.error("update failed: \(message, privacy: .public)")
                let offline = (error as? URLError).map { [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost].contains($0.code) } ?? false
                self?.phase = !manual && offline ? .idle : .failed(message)
            }
            self?.updateTask = nil
        }
    }

    // MARK: 清單

    struct Catalog: Decodable {
        var format: Int
        var latest: String
        var models: [Entry]
    }

    struct Entry: Decodable, Equatable {
        struct Blob: Decodable, Equatable { var size: Int64; var sha256: String }
        struct File: Decodable, Equatable {
            var path: String
            var size: Int64
            var sha256: String
            var parts: [Blob]?
            var blobs: [Blob] { parts ?? [Blob(size: size, sha256: sha256)] }
        }
        var id: String
        var name: String
        var family: String
        var guardRevision: Int
        var published: String
        var totalBytes: Int64
        var files: [File]

        var fileMap: [String: String] { Dictionary(files.map { ($0.path, $0.sha256) }, uniquingKeysWith: { a, _ in a }) }
    }

    enum UpdateError: Error {
        case badCatalog(String), http(Int), size(String), checksum(String)
    }

    nonisolated static func fetchLatest(_ url: URL) async throws -> Entry {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("Suikou", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw UpdateError.http(http.statusCode) }
        return try latestEntry(data)
    }

    /// 讀清單、取 latest 那一筆並檢查合不合理（規則同 Yoin 的 ASRModelEntry.validate）；不合理整份不用
    nonisolated static func latestEntry(_ data: Data) throws -> Entry {
        guard let catalog = try? PropertyListDecoder().decode(Catalog.self, from: data) else { throw UpdateError.badCatalog("decode") }
        guard catalog.format == 1 else { throw UpdateError.badCatalog("format") }
        guard let entry = catalog.models.first(where: { $0.id == catalog.latest }) else { throw UpdateError.badCatalog("latest") }
        guard isValidID(entry.id) else { throw UpdateError.badCatalog("id") }
        guard entry.family == "sensevoice-small" else { throw UpdateError.badCatalog("family") }
        guard entry.guardRevision >= minimumGuardRevision else { throw UpdateError.badCatalog("guardRevision") }
        guard !entry.files.isEmpty else { throw UpdateError.badCatalog("files") }
        var paths = Set<String>()
        var total: Int64 = 0
        for file in entry.files {
            guard isSafePath(file.path), paths.insert(file.path).inserted else { throw UpdateError.badCatalog("path") }
            guard isSHA256(file.sha256), file.size > 0 else { throw UpdateError.badCatalog("file") }
            if let parts = file.parts {
                guard !parts.isEmpty, parts.count <= 64, parts.allSatisfy({ isSHA256($0.sha256) && $0.size > 0 }),
                      parts.reduce(0, { $0 + $1.size }) == file.size else { throw UpdateError.badCatalog("parts") }
            }
            total += file.size
        }
        guard total == entry.totalBytes, total <= 1_000_000_000 else { throw UpdateError.badCatalog("totalBytes") }
        guard requiredFiles.allSatisfy(paths.contains) else { throw UpdateError.badCatalog("required") }
        return entry
    }

    nonisolated static func isValidID(_ id: String) -> Bool {
        guard (1...32).contains(id.count), id.first != "-" else { return false }
        return id.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") }
    }

    /// 相對路徑，每層是一般的名字（不能空、不能 . 開頭），只用英數與 ._-，最多 6 層
    nonisolated static func isSafePath(_ path: String) -> Bool {
        guard !path.isEmpty, path.count <= 200, !path.hasPrefix("/") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count <= 6 else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && !part.hasPrefix(".") && part.unicodeScalars.allSatisfy {
                $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "_" || $0 == "-")
            }
        }
    }

    nonisolated static func isSHA256(_ value: String) -> Bool {
        value.count == 64 && value.unicodeScalars.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    // MARK: 下載

    /// 目前裝的這份每個檔的 sha256（從 manifest.sha256 讀）
    nonisolated static func installedFiles() -> [String: String] {
        guard let text = try? String(contentsOf: installedDirectory.appendingPathComponent("manifest.sha256"), encoding: .utf8) else { return [:] }
        var map: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 { map[parts[1]] = parts[0].lowercased() }
        }
        return map
    }

    nonisolated private static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }

    nonisolated static func download(_ entry: Entry, base: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> Info {
        let fm = FileManager.default
        let dir = root.appendingPathComponent("download-\(entry.id)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // 別的版本留下的半套下載不要了
        for old in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent.hasPrefix("download-") && old.lastPathComponent != dir.lastPathComponent {
            try? fm.removeItem(at: old)
        }
        // 目前這份裡 sha256 一樣的檔直接複製
        var installedByHash: [String: URL] = [:]
        for (path, sha) in installedFiles() { installedByHash[sha] = installedDirectory.appendingPathComponent(path) }

        var needed: [Entry.File] = []
        for file in entry.files {
            let dest = dir.appendingPathComponent(file.path)
            if fileSize(dest) == file.size, (try? sha256(dest)) == file.sha256 { continue }
            try? fm.removeItem(at: dest)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let source = installedByHash[file.sha256], fileSize(source) == file.size {
                try fm.copyItem(at: source, to: dest)
                if (try? sha256(dest)) == file.sha256 { continue }
                try? fm.removeItem(at: dest)
            }
            needed.append(file)
        }
        let total = max(1, needed.reduce(Int64(0)) { $0 + $1.size })
        updateLog.info("download \(entry.id, privacy: .public): \(needed.count) files, \(total) bytes")
        var done: Int64 = 0
        progress(0)
        for file in needed {
            try Task.checkCancellation()
            let dest = dir.appendingPathComponent(file.path)
            let partial = dest.appendingPathExtension("download")
            try? fm.removeItem(at: partial)
            guard fm.createFile(atPath: partial.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            let out = try FileHandle(forWritingTo: partial)
            do {
                for blob in file.blobs {
                    try Task.checkCancellation()
                    let url = base.appendingPathComponent("blobs/\(blob.sha256).bin")
                    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
                    request.setValue("Suikou", forHTTPHeaderField: "User-Agent")
                    let (temp, response) = try await session.download(for: request)
                    defer { try? fm.removeItem(at: temp) }
                    if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw UpdateError.http(http.statusCode) }
                    guard fileSize(temp) == blob.size else { throw UpdateError.size(file.path) }
                    guard try sha256(temp) == blob.sha256 else { throw UpdateError.checksum(file.path) }
                    let input = try FileHandle(forReadingFrom: temp)
                    while let chunk = try input.read(upToCount: 4 << 20), !chunk.isEmpty { try out.write(contentsOf: chunk) }
                    try input.close()
                    done += blob.size
                    progress(min(1, Double(done) / Double(total)))
                }
                try out.close()
            } catch {
                try? out.close()
                try? fm.removeItem(at: partial)
                throw error
            }
            guard fileSize(partial) == file.size else { throw UpdateError.size(file.path) }
            guard try sha256(partial) == file.sha256 else { try? fm.removeItem(at: partial); throw UpdateError.checksum(file.path) }
            try fm.moveItem(at: partial, to: dest)
        }
        // 補上匯入要的兩個檔，再走同一條檢查、試載入、換上
        let manifest = entry.files.map { "\($0.sha256)  \($0.path)" }.joined(separator: "\n") + "\n"
        try manifest.write(to: dir.appendingPathComponent("manifest.sha256"), atomically: true, encoding: .utf8)
        let ready: [String: Any] = ["format": 1, "guardRevision": entry.guardRevision, "model": entry.family, "id": entry.id]
        try JSONSerialization.data(withJSONObject: ready, options: [.sortedKeys]).write(to: dir.appendingPathComponent("ready.json"))
        let staging = root.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        return try installFolder(dir, name: entry.name, id: entry.id, staging: staging, move: true)
    }

    nonisolated private static func fileSize(_ url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }

    nonisolated static func message(for error: Error) -> String {
        switch error {
        case let error as ImportError: return error.message
        case UpdateError.badCatalog: return zh("模型清單的內容不對，先不更新。", "The model list looks wrong, so nothing was updated.")
        case UpdateError.http(let status): return zh("模型伺服器回應錯誤（\(status)），等一下再試。", "The model server returned an error (\(status)).")
        case UpdateError.size, UpdateError.checksum: return zh("下載的檔核對不一致，下次會重新下載。", "A downloaded file didn't match its checksum and will be downloaded again.")
        case is URLError: return zh("連不上模型伺服器，等一下再試。", "Couldn't reach the model server.")
        default: return error.localizedDescription
        }
    }
}
