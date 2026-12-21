import Foundation

enum MarkKind: CaseIterable, Sendable {
    case tag, collection
    var title: String { self == .tag ? tr("labels.tags") : tr("labels.collections") }
    var create: String { self == .tag ? tr("labels.newTag") : tr("labels.newCollection") }
    func all(in records: [Clip]) -> [String] {
        Set(records.lazy.filter { !$0.hidden }.flatMap { $0.marks(self) }).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }
}

enum Names {
    static func checked(_ name: String) throws -> String {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard !value.isEmpty, value.utf8.count <= 256, value.count <= 64,
            value.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw Issue.xml(tr("labels.invalid")) }
        return value
    }
    static func replacing(_ target: String, by name: String?, in list: [String]) -> [String] {
        guard list.contains(target) else { return list }
        var result = list.filter { $0 != target }
        if let name, !result.contains(name) { result.append(name) }
        return result
    }
}

extension Clip {
    func marks(_ kind: MarkKind) -> [String] { (kind == .tag ? tags : collections) ?? [] }
    mutating func setMarks(_ names: [String], kind: MarkKind) throws {
        guard names.count <= 64 else { throw Issue.tooLarge }
        let value = names.isEmpty ? nil : names
        if kind == .tag { tags = value } else { collections = value }
    }
    var markBytes: Int {
        guard tags != nil || collections != nil else { return 0 }
        return (tags ?? []).reduce(0) { $0 + 12 + $1.utf16.count * 2 }
            + (collections ?? []).reduce(0) { $0 + 12 + $1.utf16.count * 2 }
    }
}

struct SavedFilter: Equatable, Codable, Identifiable {
    var id = UUID()
    var name: String
    var query: String
    var criteria: HistoryFilter

    static func validate(_ values: [SavedFilter]) throws {
        guard values.count <= 100, Set(values.map(\.id)).count == values.count,
            Set(values.map { $0.name.lowercased() }).count == values.count
        else { throw Issue.xml(tr("filter.conflict")) }
        for item in values {
            guard try Names.checked(item.name) == item.name, item.query.utf8.count <= 4096,
                (item.criteria.source?.utf8.count ?? 0) <= 1024
            else { throw Issue.tooLarge }
            for mark in [item.criteria.tag, item.criteria.collection].compactMap({ $0 }) { _ = try Names.checked(mark) }
        }
    }
}

enum OrganizationChange: Sendable {
    case toggle(UUID, MarkKind, String)
    case rename(MarkKind, String, String?)
    case save(SavedFilter)
    case remove(UUID)
}
