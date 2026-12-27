import Foundation
import os

/// Secondary search never opens files. Only a bounded, volatile set of decrypted
/// search bytes survives between keystrokes, scoped to this session and exact capture.
final class ExtendedSearch: Sendable {
    private struct Key: Hashable {
        let capture: UUID
        let image: Data?
        let ocr: Int?
        let digest: Data
        init(_ clip: Clip) {
            capture = clip.captureID
            image = clip.imageRevision
            ocr = clip.ocrBytes
            digest = clip.digest
        }
    }
    private struct Cache {
        var generation = 0
        var entries = [Key: Data]()
        // Remember only bounded misses for bodies too big to index. They
        // live for the current picker session, never on disk or in defaults.
        var misses = [Key: [Data]]()
        var size = 0
        var reads = 0
    }
    private let cache = OSAllocatedUnfairLock(initialState: Cache())
    private let budget: Int
    init(budget: Int = 12 * mebibyte) { self.budget = budget }
    var readCount: Int { cache.withLock { $0.reads } }
    var bytes: Int { cache.withLock { $0.size } }

    func clear() {
        cache.withLock { $0 = Cache(generation: $0.generation &+ 1) }
    }
    func endQuery() {
        cache.withLock { c in
            c.generation &+= 1
            c.misses.removeAll()
        }
    }

    func ready(_ records: [Clip]) -> Bool {
        cache.withLock { c in
            !c.entries.isEmpty && records.allSatisfy { !$0.needsFullSearch || c.entries[Key($0)] != nil }
        }
    }

    func retain(_ records: [Clip]) {
        // Invalidate even the first read, which may have left the store
        // before a delete but not yet added any bytes to this cache.
        guard
            cache.withLock({ c in
                c.generation &+= 1
                return !c.entries.isEmpty || !c.misses.isEmpty
            })
        else { return }
        let current = Set(records.filter(\.needsFullSearch).map(Key.init))
        cache.withLock { c in
            for key in c.entries.keys where !current.contains(key) {
                c.size -= c.entries.removeValue(forKey: key)?.count ?? 0
            }
            for key in c.misses.keys where !current.contains(key) { c.misses.removeValue(forKey: key) }
        }
    }

    private func matches(_ clip: Clip, terms: [SearchWords.Word], store: WorkQueue, generation: Int) throws -> Bool {
        let key = Key(clip)
        var needed = terms.filter { clip.searchIndex?.containsSearchBytes($0.folded) != true }
        guard !needed.isEmpty, needed.allSatisfy({ !$0.folded.isEmpty }) else { return false }
        let (index, misses, available) = cache.withLock { ($0.entries[key], $0.misses[key], budget - $0.size) }
        if let index { return needed.allSatisfy { index.containsSearchBytes($0.folded) } }
        if let misses,
            needed.contains(where: { word in
                misses.contains { word.folded.range(of: $0) != nil }
            })
        {
            return false
        }
        var body: Payload?
        var text: String?
        try store.finish { library in
            guard !Task.isCancelled, cache.withLock({ $0.generation == generation }),
                let index = library.records.firstIndex(where: { $0.id == clip.id }), Key(library.records[index]) == key
            else { throw CancellationError() }
            if clip.textContinues == true { body = try library.payload(at: index) }
            if clip.ocrBytes != nil { text = try library.fullRecognition(clip) }
        }
        guard
            cache.withLock({ c in
                guard c.generation == generation else { return false }
                c.reads += 1
                return true
            })
        else { throw CancellationError() }
        var fields = body?.searchableParts ?? []
        body = nil
        if let text { fields.append(text) }
        var normalized = Data()
        var cacheable = true
        // Fold on grapheme boundaries. A sliding overlap also handles long needles
        // split across blocks without retaining a second copy of very large bodies.
        let overlap = max(0, (needed.map { $0.folded.count }.max() ?? 1) - 1)
        for field in fields {
            var start = field.startIndex
            var previous = Data()
            while start < field.endIndex {
                try Task.checkCancellation()
                // Jump by byte count only if it lands on a Character boundary.
                // Otherwise count whole graphemes as before, including CRLF,
                // combining sequences and multi-scalar emoji.
                let end: String.Index
                if let step = field.utf8.index(start, offsetBy: 65536, limitedBy: field.endIndex) {
                    end =
                        step.samePosition(in: field)
                        ?? field.index(start, offsetBy: 16384, limitedBy: field.endIndex) ?? field.endIndex
                } else {
                    end = field.endIndex
                }
                let block = SearchWords.normalize(String(field[start..<end]))
                if cacheable && normalized.count + block.count + 1 <= available {
                    normalized.append(block)
                } else {
                    cacheable = false
                    normalized = Data()
                }
                if !needed.isEmpty {
                    previous.append(block)
                    needed.removeAll { previous.containsSearchBytes($0.folded) }
                    previous = Data(previous.suffix(overlap))
                }
                if !cacheable && needed.isEmpty { return true }
                start = end
            }
            if cacheable && !field.isEmpty { normalized.append(10) }
        }
        try Task.checkCancellation()
        // Cycling through a history larger than the budget must not evict
        // all the previously read entries on *every* new keystroke.
        let missing = needed.first?.folded
        cache.withLock { [normalized, cacheable] c in
            guard c.generation == generation, c.entries[key] == nil else { return }
            if cacheable && c.size + normalized.count <= budget {
                c.entries[key] = normalized
                c.size += normalized.count
                c.misses.removeValue(forKey: key)
            } else if let missing, missing.count <= 128 {
                var last = c.misses[key] ?? []
                if last.count >= 3 { last.removeFirst() }
                last.append(missing)
                c.misses[key] = last
            }
        }
        return needed.isEmpty
    }

    func search(
        _ snapshot: SearchSnapshot, scope: Scope, query: String, filter: HistoryFilter, selecting: Bool,
        store: WorkQueue, initial: SearchResult
    ) throws -> SearchResult? {
        let generation = cache.withLock { $0.generation }
        let filtered = filter.active ? filter.apply(snapshot.history) : snapshot.history
        let candidates = filtered.filter { $0.needsFullSearch && $0.canGroup(snapshot.prefs) }
        guard !candidates.isEmpty else { return nil }
        let alternatives =
            initial.rows.isEmpty || initial.suggestion != nil ? SearchSnapshot.layoutAlternatives(query) : []
        for term in [query] + alternatives {
            try Task.checkCancellation()
            var matches = Set<UUID>()
            let words = SearchWords(term)
            var kinds = [Kind: [SearchWords.Word]]()
            for clip in candidates {
                try Task.checkCancellation()
                if try autoreleasepool(invoking: {
                    try self.matches(
                        clip, terms: words.terms(for: clip.kind, cache: &kinds), store: store, generation: generation)
                }) {
                    matches.insert(clip.id)
                }
            }
            if !matches.isEmpty {
                let current = SearchSnapshot(
                    history: filtered, folders: snapshot.folders, snippetIndex: snapshot.snippetIndex,
                    prefs: snapshot.prefs)
                let rows = current.rows(
                    filter.active || selecting ? .history : scope, matching: term, extended: matches)
                return SearchResult(rows: rows, suggestion: term == query ? nil : term)
            }
            if term == initial.suggestion { break }
        }
        return nil
    }
}
