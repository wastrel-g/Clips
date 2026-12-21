import Foundation

enum JoinSeparator: Int, CaseIterable {
    case line, paragraph, space, comma, tab, none

    var title: String {
        switch self {
        case .line: return tr("new.line")
        case .paragraph: return tr("blank.line")
        case .space: return tr("space")
        case .comma: return tr("comma")
        case .tab: return tr("tab")
        case .none: return tr("no.separator")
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

/// Manual selections refer to exact captures. Collected copies have independent, ephemeral
/// identities so replacing a duplicate in history never changes a pending form field.
struct PasteQueue: Equatable {
    let id = UUID()
    private(set) var order: [UUID]
    private(set) var snapshots = [UUID: Payload]()
    private(set) var bytes = 0
    var collecting = false
    var destination: pid_t?
    var position = 0
    var prepared = false
    var total: Int { order.count }
    var remaining: ArraySlice<UUID> { order.dropFirst(position + (prepared ? 1 : 0)) }
    var progress: String { "\(position + 1)/\(total)" }
    var atEnd: Bool { prepared && remaining.isEmpty }
    var unbound: Bool { !snapshots.isEmpty && destination == nil && !prepared }
    func changed(_ pid: pid_t?) -> Bool { !unbound && destination != pid }

    init(_ copies: [UUID], destination: pid_t?) {
        order = copies
        self.destination = destination
    }

    mutating func append(_ body: Payload, prefs: Preferences) throws {
        guard collecting, !body.concealed, !prefs.excludes(body.source), !(prefs.excludeRemote && body.remote) else {
            return
        }
        let size = body.byteCount
        guard total < 256, size <= prefs.itemSize * mebibyte, bytes + size <= 32 * mebibyte else { throw Issue.tooBusy }
        let key = UUID()
        order.append(key)
        snapshots[key] = body
        bytes += size
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.position == rhs.position && lhs.prepared == rhs.prepared
            && lhs.collecting == rhs.collecting && lhs.total == rhs.total && lhs.destination == rhs.destination
    }
}

enum QueueStep { case next, back, repeatCurrent, skip }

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
        var estimatedBytes = 0
        for i in records.indices {
            let capture = records[i].captureID
            guard wanted.contains(capture) else { continue }
            positions[capture] = i
            if separator != nil { estimatedBytes += records[i].title.utf8.count }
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
        // Titles are just a sizing hint. Validate and append only full originals.
        let between = separator.value
        var joined = ""
        joined.reserveCapacity(min(limit, estimatedBytes + between.utf8.count * (copies.count - 1)))
        var remote = false
        for capture in copies {
            try autoreleasepool {
                let body = try read(capture)
                guard let text = body.text, !text.isEmpty else { throw Issue.noText }
                let delimiter = joined.isEmpty ? "" : between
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
                joined = String(start) + tr("showing.the.beginning.only")
            }
        }
        var result = Payload(text: joined)
        result.remote = remote
        return result
    }
}
