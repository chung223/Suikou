import AppKit
import SwiftUI

/// 語音輸入紀錄的視窗（docs/dictation.md §5）：上面搜尋，下面照日期分組，每筆可以複製、刪除
struct DictationHistoryView: View {
    static let windowID = "dictationHistory"
    /// 固定 24 小時制（系統設 12 小時制時，hour(amPM: .omitted) 會變成沒有上午下午的 11:40）
    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    @AppStorage(DictationSettings.historyKey) private var keep = true
    @State private var query = ""
    @State private var copied: DictationHistory.Entry.ID?
    @State private var confirmClear = false
    private let history = DictationHistory.shared

    var body: some View {
        let results = history.search(query)
        VStack(spacing: 0) {
            searchBar
            if !keep {
                HStack(spacing: 8) {
                    Text(MeetingLanguage.ui(zh: "紀錄關著，新的語音輸入不會記下來。", en: "History is off. New dictation isn't saved."))
                        .font(.callout).foregroundStyle(SuikouPalette.inkSoft)
                    Spacer()
                    Button(MeetingLanguage.ui(zh: "打開紀錄", en: "Turn on")) { keep = true }
                        .buttonStyle(.plain).foregroundStyle(SuikouPalette.clay)
                }
                .padding(.horizontal, 20).padding(.bottom, 10)
            }
            if results.isEmpty {
                empty
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(groups(results), id: \.day) { group in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(dayTitle(group.day))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(SuikouPalette.inkSoft)
                                    .padding(.leading, 4)
                                VStack(spacing: 0) {
                                    ForEach(Array(group.entries.enumerated()), id: \.element.id) { index, entry in
                                        if index > 0 { Divider().overlay(SuikouPalette.hairline).padding(.leading, 64) }
                                        row(entry)
                                    }
                                }
                                .background(RoundedRectangle(cornerRadius: 12).fill(SuikouPalette.panel))
                                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(SuikouPalette.hairline))
                            }
                        }
                    }
                    .padding(.horizontal, 20).padding(.bottom, 16)
                }
            }
            footer(count: results.count)
        }
        .background(SuikouPalette.paper)
        .frame(minWidth: 460, minHeight: 420)
        .onAppear { history.load() }
        .confirmationDialog(MeetingLanguage.ui(zh: "清除全部語音輸入紀錄？", en: "Clear all dictation history?"),
                            isPresented: $confirmClear) {
            Button(MeetingLanguage.ui(zh: "全部清除", en: "Clear All"), role: .destructive) { history.clear() }
        } message: {
            Text(MeetingLanguage.ui(zh: "清除後找不回來。已經打出去的字不受影響。", en: "This can't be undone. Text you already typed stays where it is."))
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(SuikouPalette.inkSoft)
            TextField(MeetingLanguage.ui(zh: "搜尋說過的話", en: "Search what you said"), text: $query)
                .textFieldStyle(.plain)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(SuikouPalette.inkSoft)
                    .help(MeetingLanguage.ui(zh: "清除搜尋", en: "Clear search"))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 9).fill(SuikouPalette.panel))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(SuikouPalette.hairline))
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 12)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: query.isEmpty ? "text.bubble" : "magnifyingglass")
                .font(.system(size: 30)).foregroundStyle(SuikouPalette.sage)
            Text(query.isEmpty
                 ? MeetingLanguage.ui(zh: "還沒有紀錄", en: "Nothing here yet")
                 : MeetingLanguage.ui(zh: "找不到「\(query)」", en: "No results for \"\(query)\""))
                .font(.headline).foregroundStyle(SuikouPalette.ink)
            if query.isEmpty {
                Text(MeetingLanguage.ui(zh: "用語音輸入打出去的字會留在這裡 \(DictationHistory.keepDays) 天。",
                                        en: "Text you dictate stays here for \(DictationHistory.keepDays) days."))
                    .font(.callout).foregroundStyle(SuikouPalette.inkSoft)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func footer(count: Int) -> some View {
        HStack {
            Text(query.isEmpty
                 ? MeetingLanguage.ui(zh: "\(count) 筆，只留最近 \(DictationHistory.keepDays) 天，只存在這台電腦",
                                      en: "\(count) items, kept for \(DictationHistory.keepDays) days on this Mac only")
                 : MeetingLanguage.ui(zh: "找到 \(count) 筆", en: "\(count) found"))
                .font(.caption).foregroundStyle(SuikouPalette.inkSoft)
            Spacer()
            Button(MeetingLanguage.ui(zh: "全部清除…", en: "Clear All…")) { confirmClear = true }
                .buttonStyle(.plain)
                .font(.callout)
                .foregroundStyle(history.entries.isEmpty ? SuikouPalette.inkSoft : SuikouPalette.clay)
                .disabled(history.entries.isEmpty)
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .overlay(alignment: .top) { Divider().overlay(SuikouPalette.hairline) }
    }

    private func row(_ entry: DictationHistory.Entry) -> some View {
        HStack(alignment: .top, spacing: 12) {
            // 24 小時制（「晚上 11:40」在窄欄會斷成兩行）
            Text(Self.clock.string(from: entry.date))
                .font(.callout.monospacedDigit()).foregroundStyle(SuikouPalette.inkSoft)
                .frame(width: 40, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.text)
                    .foregroundStyle(SuikouPalette.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let caption = caption(entry) {
                    Text(caption).font(.caption).foregroundStyle(SuikouPalette.inkSoft).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button { copy(entry.text, id: entry.id) } label: {
                Image(systemName: copied == entry.id ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(copied == entry.id ? SuikouPalette.sage : SuikouPalette.inkSoft)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(MeetingLanguage.ui(zh: "複製", en: "Copy"))
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .contentShape(Rectangle())
        .contextMenu {
            Button(MeetingLanguage.ui(zh: "複製", en: "Copy")) { copy(entry.text, id: entry.id) }
            if entry.kind == .dictation, let heard = entry.heard {
                Button(MeetingLanguage.ui(zh: "複製原本聽到的", en: "Copy what was heard")) { copy(heard, id: entry.id) }
            }
            Divider()
            Button(MeetingLanguage.ui(zh: "刪除", en: "Delete"), role: .destructive) {
                withAnimation(.easeOut(duration: 0.25)) { history.delete(entry.id) }
            }
        }
    }

    /// 小字：打在哪個 App；選字改寫加上說了什麼
    private func caption(_ entry: DictationHistory.Entry) -> String? {
        var parts: [String] = []
        if let app = entry.app { parts.append(app) }
        if entry.kind == .edit {
            parts.append(entry.heard.map { MeetingLanguage.ui(zh: "改寫：\($0)", en: "Edit: \($0)") }
                         ?? MeetingLanguage.ui(zh: "改寫", en: "Edit"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func copy(_ text: String, id: DictationHistory.Entry.ID) {
        TextInserter.copy(text)
        copied = id
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copied == id { copied = nil }
        }
    }

    private struct DayGroup { let day: Date; let entries: [DictationHistory.Entry] }

    private func groups(_ entries: [DictationHistory.Entry]) -> [DayGroup] {
        let calendar = Calendar.current
        // 紀錄已經是新的在前，照順序切段就好
        var result: [DayGroup] = []
        var current: [DictationHistory.Entry] = []
        var currentDay: Date?
        for entry in entries {
            let day = calendar.startOfDay(for: entry.date)
            if day != currentDay, let currentDay, !current.isEmpty {
                result.append(DayGroup(day: currentDay, entries: current))
                current = []
            }
            currentDay = day
            current.append(entry)
        }
        if let currentDay, !current.isEmpty { result.append(DayGroup(day: currentDay, entries: current)) }
        return result
    }

    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return MeetingLanguage.ui(zh: "今天", en: "Today") }
        if calendar.isDateInYesterday(day) { return MeetingLanguage.ui(zh: "昨天", en: "Yesterday") }
        return day.formatted(.dateTime.month().day().weekday())
    }
}
