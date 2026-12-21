import Foundation
import Observation

/// 語音輸入紀錄（docs/dictation.md §5）：每次語音輸入打出去的字留在這台電腦，找得回來、可以再複製。
/// 存在資料夾裡的 dictation-history.json；留 30 天、最多 2000 筆，舊的自動刪。設定裡可以關掉（關掉就不再記，舊的照留到清除為止）。
/// 不上傳、不進會議資料庫。選字改寫失敗、沒聽到聲音都不記（沒打出任何字）。
@MainActor
@Observable
final class DictationHistory {
    static let shared = DictationHistory()

    static let keepDays = 30
    static let maxEntries = 2000

    struct Entry: Codable, Identifiable, Equatable {
        enum Kind: String, Codable { case dictation, edit }

        var id = UUID()
        var date: Date
        var kind: Kind
        /// 打出去的字
        var text: String
        /// 辨識器原本聽到的（跟打出去的一樣就不存）；選字改寫時是說的修改要求
        var heard: String?
        /// 打在哪個 App（名稱）
        var app: String?
    }

    private(set) var entries: [Entry] = []
    private let file: URL
    private var loaded = false

    init(file: URL = Paths.home.appendingPathComponent("dictation-history.json")) {
        self.file = file
    }

    /// 第一次用到才讀檔（App 開著但沒用語音輸入就不讀）
    func load() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: file) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        entries = (try? decoder.decode([Entry].self, from: data)) ?? []
        if prune() { save() }
    }

    func add(_ text: String, heard: String?, app: String?, kind: Entry.Kind = .dictation, now: Date = .now) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        load()
        let heard = heard?.trimmingCharacters(in: .whitespacesAndNewlines)
        entries.insert(Entry(date: now, kind: kind, text: text,
                             heard: (heard?.isEmpty ?? true) || heard == text ? nil : heard, app: app), at: 0)
        prune(now: now)
        save()
    }

    func delete(_ id: Entry.ID) {
        load()
        entries.removeAll { $0.id == id }
        save()
    }

    func clear() {
        loaded = true
        entries = []
        Self.write(nil, to: file)
    }

    /// 搜尋打出去的字、原本聽到的和 App 名稱；空白隔開的每個詞都要有
    func search(_ query: String) -> [Entry] {
        load()
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return entries }
        return entries.filter { entry in
            let haystack = [entry.text, entry.heard ?? "", entry.app ?? ""].joined(separator: "\n")
            return words.allSatisfy { haystack.localizedStandardContains($0) }
        }
    }

    /// 刪掉超過 30 天、超過 2000 筆的；有刪回 true
    @discardableResult
    func prune(now: Date = .now) -> Bool {
        let before = entries.count
        let cutoff = now.addingTimeInterval(-Double(Self.keepDays) * 86_400)
        entries.removeAll { $0.date < cutoff }
        if entries.count > Self.maxEntries { entries.removeLast(entries.count - Self.maxEntries) }
        return entries.count != before
    }

    /// 編成 JSON 也在寫檔的佇列上做（最多 2000 筆，放在主執行緒會擋住貼上）；交出去的是這一刻的副本，順序照排隊
    private func save() {
        let snapshot = entries
        let file = file
        Self.writer.async {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(snapshot) else { return }
            Self.writeNow(data, to: file)
        }
    }

    /// 排隊寫：連續兩次語音輸入的存檔、清除不會互相蓋掉順序。不在主執行緒上的閉包，標 nonisolated
    nonisolated private static let writer = DispatchQueue(label: "suikou.dictation-history", qos: .utility)

    nonisolated private static func write(_ data: Data?, to file: URL) {
        writer.async { writeNow(data, to: file) }
    }

    /// 只在 writer 佇列上呼叫
    nonisolated private static func writeNow(_ data: Data?, to file: URL) {
        guard let data else { try? FileManager.default.removeItem(at: file); return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// 測試用：等排隊中的存檔寫完
    nonisolated static func flushWrites() { writer.sync {} }
}
