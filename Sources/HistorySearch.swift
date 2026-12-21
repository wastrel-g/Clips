import AppKit

enum CopyPeriod: Equatable, Sendable, Codable {
    case today, yesterday, week
    case custom(Date, Date)

    func range(now: Date = Date(), calendar: Calendar = .current) -> Range<Date> {
        let start = calendar.startOfDay(for: now)
        func day(_ offset: Int, from date: Date) -> Date {
            calendar.date(byAdding: .day, value: offset, to: date) ?? date
        }
        switch self {
        case .today: return start..<day(1, from: start)
        case .yesterday: return day(-1, from: start)..<start
        case .week: return day(-6, from: start)..<day(1, from: start)
        case .custom(let a, let b):
            return calendar.startOfDay(for: min(a, b))..<day(1, from: calendar.startOfDay(for: max(a, b)))
        }
    }

    var title: String {
        switch self {
        case .today: return tr("today")
        case .yesterday: return tr("yesterday")
        case .week: return tr("last.7.days")
        case .custom(let a, let b):
            let f = DateFormatter()
            f.locale = Language.locale
            f.dateStyle = .short
            return f.string(from: min(a, b)) + " – " + f.string(from: max(a, b))
        }
    }
}

struct HistoryFilter: Equatable, Sendable, Codable {
    // nil means all sources. Empty identifiers and missing attribution share one option.
    var source: String?
    var kind: Kind?
    var period: CopyPeriod?
    var pinnedOnly = false
    var tag: String?
    var collection: String?
    subscript(_ kind: MarkKind) -> String? {
        get { kind == .tag ? tag : collection }
        set { if kind == .tag { tag = newValue } else { collection = newValue } }
    }
    var active: Bool { self != Self() }
    static func sourceTitle(_ id: String) -> String {
        id.isEmpty ? tr("unknown.source") : id
    }
    var title: String {
        [
            source.map(Self.sourceTitle), kind?.name, period?.title, pinnedOnly ? tr("pinned") : nil,
            tag.map { "#" + $0 }, collection,
        ].compactMap { $0 }
            .joined(separator: " · ")
    }
    func apply(_ entries: [Clip]) -> [Clip] {
        let dates = period?.range()
        return entries.filter { clip in
            guard !clip.hidden, !pinnedOnly || clip.isPinned,
                source == nil || source == (clip.source ?? ""),
                tag.map({ clip.tags?.contains($0) == true }) != false,
                collection.map({ clip.collections?.contains($0) == true }) != false,
                dates?.contains(clip.copiedAt ?? clip.date) != false
            else { return false }
            guard let kind else { return true }
            return clip.kind == kind || clip.groupKinds?.contains(kind) == true || clip.formats?.contains(kind) == true
        }
    }
}

struct SearchResult: Sendable {
    var rows: [Row]
    var suggestion: String?
}

extension SearchSnapshot {
    func search(
        _ scope: Scope, query: String, filter: HistoryFilter, composing: Bool, selecting: Bool = false
    ) -> SearchResult {
        var entries = filter.active ? filter.apply(history) : history
        if selecting { entries.removeAll { !$0.canGroup(prefs) } }
        let snapshot = SearchSnapshot(history: entries, folders: folders, snippetIndex: snippetIndex, prefs: prefs)
        let actual: Scope = filter.active || selecting ? .history : scope
        let literal = snapshot.rows(actual, matching: query)
        guard literal.isEmpty, !composing, !Task.isCancelled else { return SearchResult(rows: literal) }
        for alternate in Self.layoutAlternatives(query) {
            if Task.isCancelled { break }
            let rows = snapshot.rows(actual, matching: alternate)
            if !rows.isEmpty { return SearchResult(rows: rows, suggestion: alternate) }
        }
        return SearchResult(rows: [])
    }

    static func layoutAlternatives(_ query: String) -> [String] {
        guard query.utf8.count <= 256 else { return [] }
        let input = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard (3...64).contains(input.count), !input.contains("."), !input.contains("  ") else { return [] }
        let en = TextLayout.en.letters(.mac) + " "
        let layouts = [
            TextLayout.ru.letters(.mac) + " ", TextLayout.uk.letters(.pc) + " ", TextLayout.uk.letters(.mac) + " ",
        ]
        var result = [String]()
        let fromEnglish = input.allSatisfy { en.contains($0) }
        for layout in layouts {
            let map = Dictionary(uniqueKeysWithValues: fromEnglish ? Array(zip(en, layout)) : Array(zip(layout, en)))
            let output = input.compactMap { map[$0] }
            guard output.count == input.count, input.contains(where: { $0.isLetter }) else { continue }
            let proposal = String(output)
            if !result.contains(proposal) { result.append(proposal) }
        }
        return result
    }
}
