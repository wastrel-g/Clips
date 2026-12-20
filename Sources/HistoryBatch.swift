import Foundation

enum JoinSeparator: Int, CaseIterable {
    case line, paragraph, space, comma, tab, none

    var title: String {
        switch self {
        case .line: return localized("Новая строка", "New line")
        case .paragraph: return localized("Пустая строка", "Blank line")
        case .space: return localized("Пробел", "Space")
        case .comma: return localized("Запятая", "Comma")
        case .tab: return localized("Табуляция", "Tab")
        case .none: return localized("Без разделителя", "No separator")
        }
    }

    var value: String {
        switch self {
        case .line: return "\n"
        case .paragraph: return "\n\n"
        case .space: return " "
        case .comma: return ", "
        case .tab: return "\t"
        case .none: return ""
        }
    }
}

/// Keep capture identities only. Row numbers, sort order and the matching rows may all change.
struct PasteQueue: Equatable {
    var remaining: ArraySlice<UUID>
    let total: Int
    var destination: pid_t?

    init(_ copies: [UUID], destination: pid_t?) {
        remaining = copies[...]
        total = copies.count
        self.destination = destination
    }

    var progress: String { "\(total - remaining.count + 1)/\(total)" }
}

extension Clip {
    func canGroup(_ prefs: Preferences) -> Bool { !hidden && !prefs.excludes(source) }
}

extension Library {
    // Resolve each capture on the serial storage queue. Never mix a preview, OCR label or
    // truncated search text with the original payload, and never return a partial result.
    func batchPayload(
        _ copies: [UUID], separator: JoinSeparator?, prefs: Preferences, preview: Bool = false
    ) throws -> Payload {
        let wanted = Set(copies)
        guard !copies.isEmpty, copies.count <= records.count, wanted.count == copies.count else {
            throw Issue.noSelection
        }
        var positions = [UUID: Int](minimumCapacity: copies.count)
        for i in records.indices {
            let capture = records[i].captureID
            guard wanted.contains(capture) else { continue }
            positions[capture] = i
            if positions.count == wanted.count { break }
        }
        guard positions.count == wanted.count else { throw Issue.missing }
        func read(_ capture: UUID) throws -> Payload {
            guard let i = positions[capture] else { throw Issue.missing }
            guard records[i].canGroup(prefs) else { throw Issue.privacy }
            let body = try payload(at: i)
            guard !body.concealed, !prefs.excludes(body.source), !body.remote || !prefs.excludeRemote else {
                throw Issue.privacy
            }
            return body
        }
        guard let separator else {
            guard copies.count == 1 else { throw Issue.noSelection }
            let body = try read(copies[0])
            guard body.filesAvailable else { throw Issue.unavailableFile }
            return body
        }
        let limit = prefs.itemSize * mebibyte
        var joined = ""
        var remote = false
        for capture in copies {
            try autoreleasepool {
                let body = try read(capture)
                guard let text = body.text, !text.isEmpty else { throw Issue.noText }
                let delimiter = joined.isEmpty ? "" : separator.value
                let size = joined.utf8.count + delimiter.utf8.count + text.utf8.count
                guard size <= limit else { throw Issue.size(size, limit) }
                joined += delimiter
                joined += text
                remote = remote || body.remote
            }
        }
        // Truncate only the presentation, on the store queue. A preview must not make
        // AppKit decode or lay out a potentially multi-megabyte string on the main thread.
        if preview {
            let start = joined.prefix(16_000)
            if start.endIndex != joined.endIndex {
                joined = String(start) + localized("\n…  Показано только начало", "\n…  Showing the beginning only")
            }
        }
        var result = Payload(text: joined)
        result.remote = remote
        return result
    }
}
