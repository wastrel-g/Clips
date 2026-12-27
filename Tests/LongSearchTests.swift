import AppKit
import CryptoKit

@MainActor
func spinUntil(_ ready: () -> Bool, seconds: TimeInterval = 5, line: Int = #line) throws {
    let end = Date().addingTimeInterval(seconds)
    while !ready() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.003)) }
    try expect(ready(), "timed out waiting for operation", line: line)
}

@MainActor
func stroke(_ code: UInt16, mods: NSEvent.ModifierFlags = [], repeating: Bool = false) throws -> NSEvent {
    try unwrap(
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: repeating, keyCode: code))
}

private func checkSearchBytes() throws {
    // Includes non-zero Data.startIndex, repeated candidates overlapping
    // the real match, zero bytes, the small-input path and the last position.
    var state: UInt64 = 108
    func byte(_ mask: UInt8) -> UInt8 {
        state = state &* 6_364_136_223_846_793_005 &+ 1
        return UInt8(truncatingIfNeeded: state >> 32) & mask
    }
    for mask: UInt8 in [1, 7, 255] {
        for length in [0, 7, 255, 256, 257, 1024, 16385] {
            let buffer = Data((0..<(length + 23)).map { _ in byte(mask) })
            let data = buffer.dropFirst(23)
            var patterns = [data, data.dropLast(), data.dropFirst(), buffer, Data()]
            for size in [1, 2, 3, 5, 9, 17, 91, 254, 256, 512] {
                patterns += [data.prefix(size), data.suffix(size), data.dropFirst(17).prefix(size)]
                for _ in 0..<4 { patterns.append(Data((0..<size).map { _ in byte(mask) })) }
            }
            // Rebase the independent Foundation reference. A one-byte
            // sliced needle itself can trap inside Data.range(of:).
            let reference = Data(Array(data))
            try expect(
                patterns.allSatisfy { query in
                    data.containsSearchBytes(query)
                        == (!query.isEmpty && reference.range(of: Data(Array(query))) != nil)
                },
                "byte search agrees with Data for length \(length), mask \(mask)")
        }
    }
}

@MainActor
func checkExtendedSearch() throws {
    try checkSearchBytes()
    let vault = try Vault(key: SymmetricKey(size: .bits256))
    let l = try Library(vault)
    let prefs = Preferences()
    let prefix = String(repeating: "я", count: 16382)
    let value = prefix + "граница" + String(repeating: "☀", count: 16111) + " Привет! cafe\u{301} 👩🏽‍💻 shared финиш"
    let single = try unwrap(l.insert(Payload(text: "shared alpha"), prefs: prefs))
    try l.insert(Payload(text: "shared beta"), prefs: prefs)
    let legacy = try unwrap(l.insert(Payload(text: value), prefs: prefs))
    var old = try unwrap(l.records.first { $0.id == legacy })
    var titleRow = old
    let simple = String(repeating: "abc", count: 3000)
    let unicode = String(repeating: "кот e\u{301} ☕️ ", count: 900)
    for title in [
        simple, unicode, " \t\n  " + unicode, "one\ntwo", "a\r\nb", "é\u{0b}next", "x\u{0c}end",
        "x\u{85}end", "😎\u{2028}end", "a\u{2029}next", "  \t\n", "",
    ] {
        titleRow.title = title
        titleRow.prepareSearch()
        let expected = title.drop(while: \.isWhitespace).prefix { !$0.isNewline }
        try expect(titleRow.label == (expected.isEmpty ? titleRow.kind.name : String(expected)), "first nonblank line")
        let full = expected.isEmpty ? titleRow.kind.name : String(expected)
        try expect(titleRow.label.shortened(160) == String(full.prefix(160)), "short title")
        for length in [1, 41, 42, 43, 159, 160, 161, 1000] {
            let prefix = full.prefix(length)
            let shown = prefix.endIndex == full.endIndex ? full : String(prefix.dropLast()) + "…"
            try expect(titleRow.displayTitle(length).utf8.elementsEqual(shown.utf8), "whole title with menu limit")
        }
    }
    try expect("е\u{301}🧑🏽‍💻".shortened(1) == "е\u{301}" && "abc".shortened(0).isEmpty, "whole graphemes")
    old.textContinues = nil
    try vault.put(old, at: "clip/" + legacy.uuidString)
    let image = try unwrap(l.insert(Payload([[Flavor(BoardType.png.rawValue, Data([1, 2]))]]), prefs: prefs))
    let ocr = String(repeating: "i", count: 25000) + " захват"
    try l.recognize(image, text: ocr, prefs: prefs)
    let reopened = try Library(vault)
    let board = NSPasteboard.withUniqueName()
    let s = try Session(library: reopened, board: board, defaults: nil, demo: true)
    let version = board.changeCount
    let snapshot = s.snapshot
    let described = snapshot.rows(.history, matching: Kind.text.name + " shared")
    try expect(described.count == 2, "localized kind and content are both required")
    try expect(
        snapshot.rows(.history, matching: Kind.image.name + " shared").isEmpty,
        "kind matches are scoped to each type and query")
    func find(_ query: String, filter: HistoryFilter = HistoryFilter()) throws -> SearchResult {
        let instant = snapshot.search(.history, query: query, filter: filter, composing: false)
        return try s.extendedSearch.search(
            snapshot, scope: .history, query: query, filter: filter, selecting: false, store: s.store, initial: instant)
            ?? instant
    }
    try expect(
        s.extendedSearch.readCount == 0 && snapshot.rows(.history, matching: "финиш").isEmpty,
        "no eager payload decryption")
    for term in ["ГРАНИЦА", "café", "👩🏽‍💻", "финиш", "привет финиш", "ghbdtn"] {
        try expect(try find(term).rows.map(\.pick) == [.history(legacy)], "full search " + term)
    }
    try expect(try find("ghbdtn").suggestion == "привет", "wrong keyboard layout is a suggestion")
    try expect(try find("захват").rows.first?.pick == .history(image), "long OCR")
    try expect(s.extendedSearch.readCount == 2 && s.extendedSearch.bytes <= 12 * mebibyte, "bounded cache")
    try expect(try find("финиш", filter: HistoryFilter(kind: .image)).rows.isEmpty, "filter applies to tail")
    try expect(
        snapshot.search(.history, query: "ghbdtn", filter: HistoryFilter(), composing: true).rows.isEmpty,
        "IME no substitution")
    try expect(s.extendedSearch.ready(snapshot.history), "all warmed records need no further debounce")
    let overflow = ExtendedSearch(budget: 12)
    func overflowSearch(_ query: String) throws -> SearchResult? {
        try overflow.search(
            snapshot, scope: .history, query: query, filter: HistoryFilter(), selecting: false,
            store: s.store, initial: SearchResult(rows: []))
    }
    try expect(
        try overflowSearch("123456") == nil && overflow.readCount == 2 && overflow.bytes <= 12,
        "oversized bodies checked without retaining the contents")
    try expect(
        try overflowSearch("12345678") == nil && overflow.readCount == 2, "an extended miss avoids another decryption")
    try expect(
        try overflowSearch("финиш")?.rows.first?.pick == .history(legacy), "new queries still search uncached content")
    overflow.endQuery()
    let last = overflow.readCount
    try expect(
        try overflowSearch("123456") == nil && overflow.readCount > last, "closing discards ephemeral query data")
    let panel = SearchPanel(s)
    panel.open(.history)
    panel.searchFor("shared")
    try expect(panel.count == 2 && panel.searchingTail, "instant matches available")
    try expect(try panel.route(stroke(125)) && panel.selectedItem == .history(single), "manual selection")
    try spinUntil({ !panel.searchingTail })
    try expect(panel.count == 3 && panel.selectedItem == .history(single), "late result preserves selection")
    panel.searchFor("граница")
    panel.searchFor("финиш")
    panel.searchFor("захват")
    try expect(try panel.route(stroke(36)), "ignore return before a full result")
    try spinUntil({ !panel.searchingTail })
    try expect(panel.selectedItem == .history(image) && board.changeCount == version, "stale query and key canceled")
    panel.searchFor("финиш")
    panel.hide()
    try expect(!panel.searchingTail && panel.count == 0, "close cancels")
    s.clearDerived()
    try drain(s)
    try expect(s.extendedSearch.bytes == 0 && s.history.allSatisfy { $0.ocrBytes == nil }, "forget full OCR and index")
    try s.store.finish { _ in
        try expect(try vault.get("ocr/" + image.uuidString, as: [String].self) == nil, "no orphaned OCR blob")
    }
    try s.finish()
}

@MainActor
private func checkCoalescedRescan(_ image: Data) throws {
    let v = try Vault(key: SymmetricKey(size: .bits256))
    let l = try Library(v)
    let p = Preferences()
    let body = Payload([[Flavor(BoardType.png.rawValue, image)]])
    let input = try unwrap(Media.Input(body, prefs: p))
    let preview = try unwrap(Media.preview(image))
    let id = try unwrap(l.insert(body, prefs: p, thumbnail: preview, revision: input.revision))
    try l.recognize(id, text: String(repeating: "x", count: 10000), prefs: p, revision: input.revision)
    let s = try Session(library: l, board: .withUniqueName(), defaults: nil, demo: true)
    s.prefs.duplicates = .keep
    let gate = DispatchSemaphore(value: 0)
    s.media.queue.async { _ = gate.wait(timeout: .now() + 10) }
    s.add(body)
    try drain(s)
    s.rescan(id)
    try drain(s)
    try expect(s.media.pending == 1 && s.media.pendingCopies == 2, "rescan joins pending duplicate")
    gate.signal()
    try spinUntil({ s.media.pending == 0 }, seconds: 10)
    try drain(s)
    try expect(
        s.history.count == 2
            && s.history.allSatisfy {
                $0.recognized?.uppercased().contains("SAMPLE") == true && $0.thumbnail == preview
            }, "explicit rescan bypasses an in-flight cached OCR prefix for both copies")
    s.prefs.maxItems = 3
    try drain(s)
    s.media.queue.async { _ = gate.wait(timeout: .now() + 10) }
    for _ in 0..<18 { s.add(body) }
    try drain(s)
    try expect(
        s.history.count == 3 && s.media.pending == 1 && s.media.pendingCopies == 3,
        "an image repeated during slow recognition retains only live members")
    gate.signal()
    try spinUntil({ s.media.pending == 0 }, seconds: 10)
    try drain(s)
    try expect(s.history.allSatisfy { $0.thumbnail != nil }, "surviving repeats all have previews")
    try s.finish()
}

@MainActor
func checkDeferredImages(image: Data, file: URL) throws {
    try checkCoalescedRescan(image)
    let board = NSPasteboard.withUniqueName()
    let s = try Session(
        library: Library(Vault(key: SymmetricKey(size: .bits256))), board: board, defaults: nil, demo: true)
    s.prefs.duplicates = .keep
    s.prefs.thumbnails = true
    s.prefs.ocr = false
    let body = Payload([[Flavor(BoardType.png.rawValue, image)]])
    let gate = DispatchSemaphore(value: 0)
    s.media.queue.async { _ = gate.wait(timeout: .now() + 10) }
    for _ in 0..<4 { s.add(body) }
    try drain(s)
    try expect(
        s.history.count == 4 && s.media.pending == 1 && s.history.allSatisfy { $0.thumbnail == nil },
        "store originals before decoding and coalesce jobs")
    s.delete(s.history.last!.id)
    try drain(s)
    gate.signal()
    try spinUntil({ s.media.pending == 0 })
    try drain(s)
    try expect(s.history.count == 3 && s.history.allSatisfy { $0.thumbnail != nil }, "no late writes to removed rows")
    s.clearDerived()
    try drain(s)
    let original = try Data(contentsOf: file)
    defer { try? original.write(to: file, options: .atomic) }
    let bookmark = Payload([[Flavor(BoardType.fileURL.rawValue, file.dataRepresentation)]])
    s.media.queue.async { _ = gate.wait(timeout: .now() + 10) }
    s.add(bookmark)
    try drain(s)
    try expect(s.media.pending == 1, "local image enqueued")
    try image.write(to: file, options: .atomic)
    gate.signal()
    try spinUntil({ s.media.pending == 0 })
    try drain(s)
    try expect(s.history.allSatisfy { $0.thumbnail == nil }, "replaced file discarded")
    for clear in [true, false] {
        s.media.queue.async { _ = gate.wait(timeout: .now() + 10) }
        s.add(body)
        try drain(s)
        if clear { s.clearDerived() } else { s.prefs.thumbnails = false }
        gate.signal()
        s.media.queue.sync {}
        try drain(s)
        try expect(s.history.allSatisfy { $0.thumbnail == nil } && s.media.pending == 0, "late thumbnail cannot return")
    }
    s.prefs.ocr = true
    let row = try unwrap(s.history.first { $0.kind == .image })
    let originalVersion = board.changeCount
    for sleep in [true, false] {
        s.media.queue.async { _ = gate.wait(timeout: .now() + 10) }
        s.copyImageText(row.id, index: 0)
        try expect(s.pendingPaste, "manual OCR started")
        if sleep {
            s.suspend(Notification(name: NSWorkspace.willSleepNotification))
            s.resume(Notification(name: NSWorkspace.didWakeNotification))
        } else {
            s.clearDerived()
        }
        try expect(!s.pendingPaste, "canceled OCR releases paste state immediately")
        gate.signal()
        s.media.queue.sync {}
        try drain(s)
        try expect(board.changeCount == originalVersion && !s.pendingPaste, "late canceled OCR cannot change clipboard")
    }
    try s.finish()
}
