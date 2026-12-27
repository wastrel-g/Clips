import AppKit
import CryptoKit

func checkSearchNormalization() throws {
    func compare(_ text: String) throws {
        let expected = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        try expect(SearchWords.normalize(text) == Data(expected.utf8), "same search bytes as Foundation")
    }
    let bytes = (0...255).map { UInt8($0 & 127) }
    for count in 0...bytes.count {
        let text = String(decoding: bytes.prefix(count), as: UTF8.self)
        try compare(text)
        try compare(text + "Ёıİß")
    }
    for mark in ["e\u{301}", "①Ｓ", "👩🏽‍💻", "اِمروز", "ЙЦук ёжик", "再"] {
        for offset in 0...16 {
            try compare(String(repeating: "A", count: offset) + mark + String(repeating: "Z", count: 16 - offset))
        }
    }
}

@MainActor
func checkUTF8SearchBoundaries() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let initial = board.changeCount
    let prefs = Preferences()
    let library = try Library(Vault(key: SymmetricKey(size: .bits256)))
    let boundary = 65536
    let variants = [
        ("CrossBlock", 5, "crossblock"),
        ("ёжик", 1, "ЁЖИК"),
        ("cafe\u{301}ine", 4, "CAFÉINE"),
        ("👩🏽‍💻final", 6, "👩🏽‍💻FINAL"),
        ("\r\nLastLine", 1, "lastline"),
    ]
    var probes = [(UUID, String)]()
    for (word, before, query) in variants {
        let text = String(repeating: "a", count: boundary - before) + word + String(repeating: "z", count: 100)
        let id = try unwrap(library.insert(Payload(text: text), prefs: prefs))
        probes.append((id, query))
    }
    let session = try Session(library: library, board: board, defaults: nil, demo: true)
    let snapshot = session.snapshot
    // Only the extended search of a bounded number of small payloads may start earlier.
    func delay(_ clips: [Clip], _ query: String = "query") -> UInt64 {
        SearchPanel.tailDelay(clips, query: query, gap: nil)
    }
    try expect(delay(snapshot.history) == 40_000_000, "bounded first search")
    try expect(delay(snapshot.history, "え") == 80_000_000, "one character can start a series of edits")
    try expect(delay(snapshot.history, "👩🏽‍💻") == 80_000_000, "wait on a single grapheme")
    var candidate = try unwrap(snapshot.history.first)
    candidate.size = 2 * mebibyte
    candidate.ocrBytes = nil
    try expect(delay([candidate]) == 40_000_000, "payload at the threshold")
    candidate.ocrBytes = 1
    try expect(delay([candidate]) == 80_000_000, "count recognition bytes as well")
    candidate.size = 1
    try expect(delay(Array(repeating: candidate, count: 8)) == 40_000_000, "eight small candidates")
    try expect(delay(Array(repeating: candidate, count: 9)) == 80_000_000, "many candidates keep the full delay")
    candidate.ocrBytes = -1
    try expect(delay([candidate]) == 80_000_000, "invalid OCR size")
    candidate.ocrBytes = Int.max
    try expect(delay([candidate]) == 80_000_000, "unbounded OCR size")
    candidate.size = -1
    try expect(delay([candidate]) == 80_000_000, "invalid body size")
    candidate.size = Int.max
    try expect(delay([candidate]) == 80_000_000, "unbounded body size")
    let pauses: [(UInt64, UInt64)] = [
        (0, 40_000_000), (16_000_000, 40_000_000), (45_000_000, 65_000_000),
        (65_000_000, 80_000_000), (UInt64.max, 80_000_000),
    ]
    for (gap, expected) in pauses {
        try expect(
            SearchPanel.tailDelay(snapshot.history, query: "query", gap: gap) == expected,
            "bounded pause while another search is pending")
    }
    for budget in [16, mebibyte] {
        let engine = ExtendedSearch(budget: budget)
        for (id, query) in probes {
            let filter = HistoryFilter()
            let first = snapshot.search(.history, query: query, filter: filter, composing: false)
            try expect(first.rows.isEmpty, "match is beyond the summary")
            let full = try engine.search(
                snapshot, scope: .history, query: query, filter: filter, selecting: false,
                store: session.store, initial: first)
            try expect(full?.rows.map(\.pick) == [.history(id)], "complete UTF-8 match at a block boundary")
            try expect(engine.bytes <= budget, "extended search stays within its budget")
        }
    }
    try expect(board.changeCount == initial, "search does not take clipboard ownership")
    try session.finish()
}

private final class InterruptedItem: NSObject, NSPasteboardItemDataProvider {
    enum FailureMode { case absent, replacement, lateMarker, lateOrigin }
    let failure: FailureMode
    private(set) var replaced = false

    init(_ failure: FailureMode) { self.failure = failure }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: BoardType) {
        switch failure {
        case .absent: return
        case .replacement:
            guard let pasteboard else { return }
            pasteboard.clearContents()
            replaced = pasteboard.setString("replacement", forType: .string)
        case .lateMarker: replaced = item.setData(Data(), forType: .secret)
        case .lateOrigin: replaced = item.setString("org.example.Denied", forType: .origin)
        }
        item.setData(Data("<p>two</p>".utf8), forType: type)
    }
}

@MainActor
func checkGroupIntegrity(_ directory: URL) throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let prefs = Preferences()
    var watcher = BoardMonitor(board)
    for failure in [InterruptedItem.FailureMode.absent, .replacement] {
        let first = try unwrap(Payload(text: "one").objects().first)
        let second = try unwrap(Payload(text: "two").objects().first)
        let provider = InterruptedItem(failure)
        try expect(second.setDataProvider(provider, forTypes: [.html]), "publish a promised final representation")
        let generation = board.clearContents()
        try expect(board.writeObjects([first, second]), "publish both items")
        try expect(board.pasteboardItems?.last?.types.contains(.html) == true, "HTML was explicitly declared")
        try expect(
            try watcher.sample(board, active: nil, prefs: prefs) == nil, "never return the first part of a group")
        if failure == .replacement {
            try expect(provider.replaced && generation != board.changeCount, "provider changed owners during read")
            try expect(
                try watcher.sample(board, active: nil, prefs: prefs)?.text == "replacement", "observe the new owner")
        } else {
            try expect(watcher.needsQuickRetry, "missing bytes use bounded publication retries")
            for _ in 0..<3 {
                try expect(try watcher.sample(board, active: nil, prefs: prefs) == nil, "no partial retry")
            }
            try expect(!watcher.needsQuickRetry && watcher.count == generation, "stop retrying a broken provider")
        }
    }

    for failure in [InterruptedItem.FailureMode.lateMarker, .lateOrigin] {
        var filtered = prefs
        filtered.excluded["org.example.Denied"] = "Excluded"
        let first = try unwrap(Payload(text: "one").objects().first)
        let last = try unwrap(Payload(text: "two").objects().first)
        let provider = InterruptedItem(failure)
        try expect(last.setDataProvider(provider, forTypes: [.html]), "publish a delayed representation")
        let generation = board.clearContents()
        try expect(board.writeObjects([first, last]), "publish before the late change")
        let initial = try unwrap(board.pasteboardItems)
        try expect(!initial[0].types.contains(.secret) && !initial[1].types.contains(.secret), "no early marker")
        try expect(initial[1].string(forType: .origin) == "", "initially unrestricted source")
        let early = try watcher.sample(board, active: nil, prefs: filtered)
        try expect(provider.replaced && board.changeCount == generation, "same owner changes only the final item")
        let final = try unwrap(board.pasteboardItems)
        if failure == .lateMarker {
            try expect(!final[0].types.contains(.secret) && final[1].types.contains(.secret), "late final marker")
        } else {
            try expect(final[1].string(forType: .origin) == "org.example.Denied", "same type, changed source")
        }
        try expect(early == nil && watcher.needsQuickRetry, "discard the entire in-flight group")
        let settled = try watcher.sample(board, active: nil, prefs: filtered)
        try expect(settled == nil && !watcher.needsQuickRetry && watcher.count == generation, "no forbidden retry")
    }

    var first = Payload(text: "first")
    first.source = "org.example.First"
    var last = Payload(text: "last")
    last.source = "org.example.Last"
    let objects = try first.objects() + last.objects()
    board.clearContents()
    try expect(board.writeObjects(objects), "publish a mixed-origin copy")
    let captured = try unwrap(watcher.sample(board, active: nil, prefs: prefs))
    try expect(
        captured.items == first.items + last.items && captured.source(at: 0) == first.source
            && captured.source(at: 1) == last.source, "each origin follows its own bytes")
    var invalid = captured
    invalid.itemSources = ["only one"]
    let stamp = board.changeCount
    try mustFail("reject a truncated source list") { try watcher.write(invalid, to: board) }
    try expect(board.changeCount == stamp, "failure before taking ownership")
    try mustFail("reject malformed origins on import") {
        try ArchiveItem(digest: invalid.fingerprint, body: invalid, date: Date()).validate()
    }
    let key = SymmetricKey(size: .bits256)
    let url = directory.appendingPathComponent("mixed.sqlite")
    let id = try autoreleasepool {
        let library = try Library(Vault(url: url, key: key))
        try library.confirmLaunch()
        let id = try unwrap(library.insert(captured, prefs: prefs))
        var large = captured
        large.items[0].append(Flavor(BoardType.html.rawValue, Data(repeating: 65, count: mebibyte)))
        let other = try unwrap(library.insert(large, prefs: prefs))
        try expect(try library.payload(other) == large, "large-body encoder preserves distinct origins")
        return id
    }
    let reopened = try Library(Vault(url: url, key: key))
    let copy = try reopened.payload(id)
    try expect(copy == captured, "source order after reopening the encrypted library")
    try watcher.write(copy, to: board)
    let expected = [first.source, last.source]
    try expect(board.pasteboardItems?.map { $0.string(forType: .origin) } == expected, "source order after delivery")
    let record = try unwrap(reopened.records.first { $0.id == id })
    let offer = try reopened.drag([record.captureID], prefs: prefs)
    try expect(offer.value(1, type: .origin) == Data("org.example.Last".utf8), "correct origin in drag provider")
    offer.cancel()
    try expect(offer.value(1, type: .origin) == nil, "cancel also revokes metadata")
    var denied = prefs
    denied.excluded["org.example.Last"] = "Excluded"
    try expect(!record.canGroup(denied) && copy.isExcluded(by: denied), "later exclusions cover all origins")
    try mustFail("no drag through an excluded second item") {
        _ = try reopened.drag([record.captureID], prefs: denied)
    }
    try expect(try reopened.insert(copy, prefs: denied) == nil, "check all origins before storage")

    // A digest identifies the bytes, independently of the source list.
    let broken = try Vault(key: key)
    try broken.put(invalid, at: "body/" + record.id.uuidString)
    let target = directory.appendingPathComponent("invalid-origins.sqlite")
    try expect(invalid.fingerprint == record.digest, "identical bytes with malformed origins")
    try mustFail("no recovery export with a truncated origin list") {
        try broken.exportVerified([record], folders: [], to: target)
    }
    try expect(!FileManager.default.fileExists(atPath: target.path), "no partial recovery export")
}

@MainActor
func checkMenuInvalidation() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let store = try Library(Vault(key: SymmetricKey(size: .bits256)))
    try store.insert(Payload(text: "before"), prefs: Preferences())
    let session = try Session(library: store, board: board, defaults: nil, demo: true)
    let menus = Menus(session)
    let original = menus.commandMenu(.history)
    try expect(menus.commandMenu(.history) === original, "unchanged history reuses its command menu")
    session.prefs.numbers.toggle()
    let renamed = menus.commandMenu(.history)
    try expect(renamed !== original, "format and shortcut changes invalidate the menu")
    session.add(Payload(text: "after"))
    try drain(session)
    let updated = menus.commandMenu(.history)
    try expect(renamed !== updated, "new copy invalidates the menu")
    session.suspend(Notification(name: NSWorkspace.sessionDidResignActiveNotification))
    let locked = menus.commandMenu(.history)
    try expect(locked !== updated && !locked.items.contains { $0.representedObject is Pick }, "no choices while locked")
    session.resume(Notification(name: NSWorkspace.sessionDidBecomeActiveNotification))
    try expect(menus.commandMenu(.history) !== updated, "old menu cannot resurface on unlock")
    try session.setMemoryOnly(true)
    try expect(menus.commandMenu(.history) !== menus.commandMenu(.history), "temporary history bypasses reuse")
    try session.finish()
}

@MainActor
func checkPrivateStorage(_ directory: URL) throws {
    let root = directory.appendingPathComponent("privacy-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let file = root.appendingPathComponent("private.sqlite")
    let key = SymmetricKey(size: .bits256)
    let tokens = (0..<9).map { _ in UUID().uuidString }
    let prefs = Preferences()
    let folders = [Folder(name: tokens[1], snippets: [Snippet(name: tokens[2], text: tokens[3])])]
    var body = Payload(text: tokens[0])
    body.source = "org.example." + tokens[4]
    body.items.append(Payload(text: "second item").items[0])
    body.itemSources = [try unwrap(body.source), "org.example." + tokens[7]]
    func inspect(_ live: Bool) throws {
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        if live {
            try expect(
                Set(files.map(\.lastPathComponent)).isSuperset(of: [
                    "private.sqlite", "private.sqlite-wal", "private.sqlite-shm",
                ]), "observe the open database, WAL and SHM")
        }
        for file in files {
            let bytes = try Data(contentsOf: file)
            for token in tokens {
                for encoding in [String.Encoding.utf8, .utf16LittleEndian, .utf16BigEndian] {
                    let needle = try unwrap(token.data(using: encoding))
                    try expect(bytes.range(of: needle) == nil, "no plaintext content or metadata in SQLite or sidecars")
                }
            }
            try expect(
                key.withUnsafeBytes { bytes.range(of: Data($0)) == nil }, "no key material in SQLite or sidecars")
        }
    }
    let saved = try autoreleasepool {
        let vault = try Vault(url: file, key: key)
        let lib = try Library(vault)
        try lib.confirmLaunch()
        try lib.optimizeHistory()
        try lib.saveFolders(folders)
        let id = try unwrap(lib.insert(body, prefs: prefs))
        try lib.organize(.toggle(id, .tag, tokens[5]), prefs: prefs)
        try lib.recognize(id, text: tokens[6], prefs: prefs)
        try inspect(true)
        let backup = root.appendingPathComponent("recovery.sqlite")
        try lib.exportReadable(to: backup)
        try autoreleasepool {
            let copy = try Library(Vault(url: backup, key: key))
            try expect(try copy.payload(id) == body && copy.folders() == folders, "complete encrypted backup")
            let mode = try FileManager.default.attributesOfItem(atPath: backup.path)[.posixPermissions] as? NSNumber
            try expect(mode?.intValue == 0o600, "private backup permissions")
            try inspect(true)
        }
        try FileManager.default.removeItem(at: backup)

        // The WAL can hold new encrypted rows even when the main database
        // does not change. Check both files while the durable connection is open.
        let wal = root.appendingPathComponent("private.sqlite-wal")
        let databaseBefore = try Data(contentsOf: file)
        let journalBefore = try Data(contentsOf: wal)
        try lib.switchHistory(memory: true)
        try lib.apply(prefs)
        let transient = try unwrap(lib.insert(Payload(text: tokens[8]), prefs: prefs))
        try lib.recognize(transient, text: tokens[8], prefs: prefs)
        try expect(try lib.payload(transient).text == tokens[8], "usable temporary record with a live disk library")
        try inspect(true)
        try expect(
            try Data(contentsOf: file) == databaseBefore && Data(contentsOf: wal) == journalBefore,
            "a temporary history never writes to the original database or its WAL")
        try lib.switchHistory(memory: false)
        try expect(try lib.records.map(\.id) == [id] && lib.payload(id) == body, "only the durable item returns")
        try mustFail("temporary payload cannot be reloaded") { _ = try lib.payload(transient) }
        try inspect(true)
        try vault.preventGrowthForTest()
        try mustFail("SQLITE_FULL on a history write must fail") {
            try lib.insert(Payload(text: String(repeating: "a", count: mebibyte)), prefs: prefs)
        }
        try expect(try lib.records.map(\.id) == [id] && lib.payload(id) == body, "failed copy leaves old data intact")
        try inspect(true)
        return id
    }
    try inspect(false)
    try mustFail("unavailable original key") { _ = try Vault(url: file, key: SymmetricKey(size: .bits256)) }
    let reopened = try Library(Vault(url: file, key: key))
    let row = try unwrap(reopened.records.first)
    try expect(
        try row.id == saved && reopened.payload(saved) == body && reopened.folders() == folders
            && row.tags == [tokens[5]] && reopened.fullRecognition(row) == tokens[6],
        "durability after disk and key errors")
    try inspect(false)
}

@MainActor
func checkRankUpdates(_ folder: URL) throws {
    let path = folder.appendingPathComponent("ranks.sqlite")
    let key = SymmetricKey(size: .bits256)
    let vault = try Vault(url: path, key: key)
    let lib = try Library(vault)
    var prefs = Preferences()
    prefs.maxItems = 64
    try lib.confirmLaunch()
    try lib.apply(prefs)
    var ids = [UUID]()
    for i in 0..<64 { ids.append(try unwrap(lib.insert(Payload(text: "row \(i)"), prefs: prefs))) }
    let creation = Array(ids.reversed())
    try expect(lib.records.map(\.id) == creation, "fill to capacity")
    let old = ids[3]
    try lib.setPinned(true, captureID: old, prefs: prefs)
    let ocr = String(repeating: "abc", count: 5000)
    try lib.recognize(old, text: ocr, prefs: prefs)
    let ocrKey = "ocr/" + old.uuidString
    try expect(try vault.keys().contains(ocrKey), "save a complete OCR tail on a full history")
    let before = lib.records
    var replacement = Payload(text: "row 3")
    replacement.source = "org.example.New"
    try withFixture(
        path,
        sql: """
            CREATE TRIGGER rejectReplace BEFORE UPDATE ON vault WHEN NEW.id LIKE 'clip/%'
            BEGIN SELECT RAISE(FAIL,'simulate a metadata failure'); END;
            """)
    try mustFail("failed duplicate replacement cannot advance ranks") {
        try lib.insert(replacement, prefs: prefs, revision: Data([2]))
    }
    try expect(
        try lib.records == before && lib.payload(old).source == nil && vault.keys().contains(ocrKey),
        "failed duplicate preserves body, pin, rank and OCR")
    try withFixture(path, sql: "DROP TRIGGER rejectReplace")
    try expect(try lib.insert(replacement, prefs: prefs, revision: Data([2])) == old, "retry the same duplicate")
    let after = try unwrap(lib.records.first)
    try expect(after.id == old && after.isPinned && after.captureID != old, "new capture keeps its pin")
    try expect(
        try !vault.keys().contains(ocrKey) && lib.payload(old) == replacement,
        "replace the original and remove stale OCR in the same transaction")
    let used = [old] + creation.filter { $0 != old }
    try expect(lib.records.map(\.id) == used, "only the touched row moves")
    let disk = try Library(Vault(url: path, key: key))
    disk.sortOnly(.used)
    try expect(disk.records.map(\.id) == used, "reopen by last use")
    disk.sortOnly(.created)
    try expect(disk.records.map(\.id) == creation, "reopen by creation")
    prefs.sort = .created
    try lib.apply(prefs)
    try lib.touch(old, prefs: prefs)
    try expect(lib.records.map(\.id) == creation, "a touch respects creation order")
    prefs.maxItems = 4
    try lib.touch(old, prefs: prefs)
    try expect(lib.records.map(\.id) == [ids[63], ids[62], ids[61], old], "a smaller capacity reapplies retention")
    prefs.duplicates = .ignore
    try expect(try lib.insert(replacement, prefs: prefs) == nil, "retained digest remains present")
    try expect(try lib.insert(Payload(text: "row 1"), prefs: prefs) != nil, "no stale count for an evicted digest")
}

@MainActor
func checkSnippetActivation() throws {
    let store = try Library(Vault(key: SymmetricKey(size: .bits256)))
    try store.confirmLaunch()
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let group = Folder(name: "Parent")
    let children = (0..<230).map { Snippet(name: "\($0)", text: "value \($0)") }
    let nested = Folder(name: "Child", snippets: children, parentID: group.id)
    try store.saveFolders([group, nested])
    let s = try Session(library: store, board: board, defaults: nil, demo: true)
    let id = children[229].id
    try expect(s.snippet(id) == children[229], "active after load")
    var folders = s.folders
    folders[0].enabled = false
    s.updateFolders(folders, delay: true)
    try expect(s.snippet(id) == nil && s.snippetIndex[id] == nil, "disable an entire subtree")
    var changed = children[229]
    changed.text.append("x")
    s.editSnippet(changed, folder: 1, at: 229)
    try expect(s.snippet(id) == nil && s.snippetIndex[id] == nil, "editing a disabled child cannot enable it")
    s.updateFolders(try FolderTree.moving(nested.id, under: nil, in: s.folders), delay: true)
    try expect(s.snippet(id) == changed && s.snippetIndex[id] != nil, "moving to root restores the new text")
    folders = s.folders
    folders[1].snippets.swapAt(0, 229)
    s.updateFolders(folders, delay: true)
    try expect(s.snippet(id) == changed, "reorder keeps snippet identity")
    changed.text.append("y")
    s.editSnippet(changed, folder: 1, at: 0)
    try s.finish()
    try expect(try store.folders()[1].snippets[0] == changed, "a final single-character edit persists after moves")
}

@MainActor
func checkMediaOverflow() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let library = try Library(Vault(key: SymmetricKey(size: .bits256)))
    let s = try Session(library: library, board: board, defaults: nil, demo: true)
    s.prefs.maxItems = 72
    s.prefs.thumbnails = true
    s.prefs.ocr = false
    try drain(s)
    let images = try (1...72).map { width -> Payload in
        let image = try fixtureImage(w: width + 15, h: 31, alpha: false)
        return Payload([[Flavor(BoardType.png.rawValue, try ImageFormat.png.encode(image))]])
    }
    for cancel in [true, false] {
        let gate = DispatchSemaphore(value: 0)
        s.media.queue.async { _ = gate.wait(timeout: .now() + 15) }
        defer { gate.signal() }
        for image in images { s.add(image) }
        try drain(s)
        try expect(
            s.history.count == 72 && s.media.pendingCopies == 72 && s.media.readyCount == 64,
            "overflow holds tokens for every captured image, with at most 64 decoder requests")
        if cancel {
            s.suspend(Notification(name: NSWorkspace.willSleepNotification))
            try expect(s.media.pending == 0 && s.media.pendingCopies == 0, "sleep cancels delayed work")
        } else {
            // Evict the first captured copy and remove a different one that is still deferred.
            s.add(Payload(text: "next"))
            try drain(s)
            let removed = s.history[2]
            s.delete(removed.id)
            try drain(s)
            try expect(s.history.count == 71 && !s.history.contains { $0.id == removed.id }, "removed while waiting")
        }
        gate.signal()
        s.media.queue.sync {}
        try spinUntil({ s.media.pending == 0 }, seconds: 15)
        try drain(s)
        if cancel {
            s.resume(Notification(name: NSWorkspace.didWakeNotification))
            try expect(s.history.count == 72 && s.history.allSatisfy { $0.thumbnail == nil }, "no late preview")
            s.clear(includingPinned: true)
            try drain(s)
            try expect(s.history.isEmpty, "fresh history after cancellation")
        } else {
            let thumbnails = s.history.compactMap(\.thumbnail)
            try expect(
                thumbnails.count == images.count - 2 && thumbnails.allSatisfy { Media.menuThumbnail($0) != nil },
                "every remaining original has a valid preview")
        }
    }
    try s.finish()
}

@MainActor
func checkLargeSnippetEdits(_ directory: URL) throws {
    let url = directory.appendingPathComponent("large-edits.sqlite")
    let key = SymmetricKey(size: .bits256)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let snippets = (0..<2100).map { Snippet(name: "Item \($0)", text: "original \($0)") }
    let parent = Folder(name: "Large", snippets: snippets)
    var expected = [parent, Folder(name: "Child", parentID: parent.id)]
    try autoreleasepool {
        let vault = try Vault(url: url, key: key)
        let library = try Library(vault)
        try library.confirmLaunch()
        try library.saveFolders(expected)
        let session = try Session(library: library, board: board, defaults: nil, demo: true)

        @MainActor func type(_ text: String, _ index: Int) {
            expected[0].snippets[index].text = text
            session.editSnippet(expected[0].snippets[index], folder: 0, at: index)
        }
        @MainActor func flush(_ title: String) throws {
            session.saveFolders()
            try drain(session)
            try expect(!session.snippetError && session.folders == expected, title)
            try expect(try library.folders() == expected, "verified encrypted snapshot after " + title)
        }

        for suffix in ["a", "ab", "abc"] { type(suffix, 2047) }
        try flush("several keystrokes on the same row")
        try expect(session.folderWrites == 1, "one transaction for one pending row")
        type("first", 0)
        type("last", 2099)
        try flush("pending edits of two different rows")
        type("queued", 10)
        session.saveFolders()
        type("next", 11)
        type("third", 12)
        try drain(session)
        try expect(try library.folders() == expected, "changes arriving during a commit survive the next commit")

        type("move me", 700)
        let moved = expected[0].snippets.remove(at: 700)
        expected[1].snippets.append(moved)
        session.updateFolders(expected, delay: true)
        type("after move", 700)
        try flush("structural change between two direct edits")
        try expect(session.snippet(moved.id) == moved, "moved snippet keeps its identity and new body")

        let confirmed = expected
        try vault.preventGrowthForTest()
        type(String(repeating: "large edit ", count: 100_000), 21)
        session.saveFolders()
        try drain(session)
        try expect(session.snippetError && session.folders == expected, "a failed write keeps the pending text")
        try expect(try library.folders() == confirmed, "a failed transaction leaves the last commit intact")
        type("recovered", 21)
        type("another", 22)
        try flush("retry after a failed write")
        type("last keystroke", 23)
        try session.finish()
    }
    let reopened = try Library(Vault(url: url, key: key))
    try expect(!reopened.recovering && !reopened.unreadableFolders, "valid library after exit")
    try expect(try reopened.takeInitialFolders() == expected, "all edits and moves survive a fresh process load")
}

@MainActor
func checkSourceBoundaries(_ directory: URL) throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let settings = Preferences()
    var watcher = BoardMonitor(board)
    let beginning = String(repeating: "a", count: 1023)
    let names = [beginning + "b", beginning + "c"]
    let key = SymmetricKey(size: .bits256)
    let url = directory.appendingPathComponent("source-boundary.sqlite")

    @MainActor func publish(_ sources: [String]) throws {
        let objects = try sources.enumerated().map { index, name in
            var body = Payload(text: "item \(index)")
            body.source = name
            return try unwrap(body.objects().first)
        }
        board.clearContents()
        try expect(board.writeObjects(objects), "publish a source on every item")
    }

    try publish(names)
    let result = try unwrap(watcher.sample(board, active: nil, prefs: settings))
    try expect(result.itemSources == names, "a long shared prefix is not a shared identity")
    try ArchiveItem(digest: result.fingerprint, body: result, date: Date()).validate()
    let id = try autoreleasepool {
        let lib = try Library(Vault(url: url, key: key))
        try lib.confirmLaunch()
        return try unwrap(lib.insert(result, prefs: settings))
    }
    let library = try Library(Vault(url: url, key: key))
    let clip = try unwrap(library.records.first)
    let copy = try library.payload(id)
    var later = settings
    later.excluded[names[1]] = "New exclusion"
    try expect(copy.itemSources == names && clip.id == id, "identities after reopening")
    try expect(!clip.canGroup(later) && copy.isExcluded(by: later), "second identity survives a later exclusion")
    try mustFail("drag must still check the final source") {
        _ = try library.drag([clip.captureID], prefs: later)
    }
    try watcher.write(copy, to: board)
    try expect(board.pasteboardItems?.map { $0.string(forType: .origin) } == names, "no truncated source on delivery")

    for sources in [[beginning + "я"], ["short", beginning + "я"]] {
        try publish(sources)
        let count = board.changeCount
        do {
            _ = try watcher.sample(board, active: nil, prefs: settings)
            throw Failure.expected("an oversized source must reject the entire publication")
        } catch Issue.tooLarge {}
        try expect(watcher.count == count && board.changeCount == count, "no retry or partial replacement")
    }
    try publish(["safe"])
    try expect(try watcher.sample(board, active: nil, prefs: settings)?.source == "safe", "next owner is unaffected")

    // The two labels are equivalent for exclusion policies, but the
    // bytes delivered to the receiving app must match the latest copy.
    let first = "org.example.\u{e9}"
    let second = "org.example.e\u{301}"
    try expect(first == second && !first.utf8.elementsEqual(second.utf8), "distinct UTF-8 markers")
    for count in [1, 2] {
        let local = try Library(Vault(key: key))
        var previous: UUID?
        let copies =
            count == 1
            ? [[first], [second]]
            : [[first, second], [second, first], ["fixed", first], ["fixed", second]]
        for origins in copies {
            try publish(origins)
            var capture = try unwrap(watcher.sample(board, active: nil, prefs: settings))
            capture.items[0].append(Flavor(BoardType.html.rawValue, Data(repeating: 65, count: mebibyte)))
            let id = try unwrap(local.insert(capture, prefs: settings))
            try expect(previous == nil || previous == id, "duplicate moves the existing record")
            previous = id
            let row = try unwrap(local.records.first)
            let saved = try local.payload(id)
            let drag = try local.drag([row.captureID], prefs: settings)
            defer { drag.cancel() }
            try watcher.write(saved, to: board)
            let delivered = try unwrap(board.pasteboardItems)
            try expect(delivered.count == count, "all items in the same order")
            for i in origins.indices {
                let bytes = Data(origins[i].utf8)
                try expect(delivered[i].data(forType: .origin) == bytes, "duplicate retains the exact source marker")
                try expect(drag.value(i, type: .origin) == bytes, "drag retains the exact source marker")
            }
        }
    }

    // Avoid publishing a thousand items to AppKit just to test the encrypted encoder.
    let prefix = "я" + String(repeating: "a", count: 1019)
    let labels = (0..<1000).map { prefix + String(format: "%03d", $0) }
    let tail = String(repeating: "x", count: 1050)
    var many = Payload(
        (0..<1000).map { [Flavor(BoardType.string.rawValue, Data((String($0) + tail).utf8))] },
        source: labels.first)
    many.itemSources = labels
    try expect(many.validSources && many.byteCount > mebibyte, "maximum group with distinct UTF-8 source metadata")
    let store = try Vault(key: SymmetricKey(size: .bits256))
    let bodyID = "body/" + UUID().uuidString
    let bytes = try store.seal(many, id: bodyID)
    try store.transaction { try store.write(bytes, at: bodyID) }
    let restored = try unwrap(store.get(bodyID, as: Payload.self))
    try expect(restored == many, "the encoded group retains the full bodies and every origin")
}

@MainActor
func checkVisibleHistory() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let library = try Library(Vault(key: SymmetricKey(size: .bits256)))
    var p = Preferences()
    p.protect = false
    for i in 0..<30 {
        try library.insert(Payload(text: "copy \(i)", concealed: i == 2 || i == 15 || i == 29), prefs: p)
    }
    let all = library.records.map(\.id)
    let allowed = library.records.filter { !$0.hidden }.map(\.id)
    let s = try Session(library: library, board: board, defaults: nil, demo: true, startingUpdate: true)
    try expect(all.count == 30 && allowed.count == 27 && s.prefs.protect, "exercise a mixed pre-policy snapshot")
    try expect(s.history.map(\.id) == allowed, "enforce protection at launch without discarding history")
    s.prefs.protect = false
    try drain(s)
    try expect(s.history.map(\.id) == all, "an explicit opt-out shows the complete ordered snapshot")
    var received = false
    var leaked = false
    s.add(Payload(text: "in flight")) { saved in
        received = saved
        leaked = s.history.contains(where: \.hidden)
    }
    // Complete the store write, but do not service its queued main-thread callback yet.
    try s.store.finish { _ in }
    s.prefs.protect = true
    try expect(!s.history.contains(where: \.hidden), "an immediate policy change hides old rows")
    try drain(s)
    try expect(
        received && !leaked && !s.history.contains(where: \.hidden),
        "a delayed delivery observes the new privacy setting")
    let prior = s.history
    s.add(Payload(text: "newest"))
    try drain(s)
    try expect(s.history.first?.title == "newest" && prior.first?.title == "in flight", "independent snapshots")
    try s.finish()
}

func checkBodyEncoding(_ directory: URL) throws {
    let path = directory.appendingPathComponent("payload-encoding.sqlite")
    let key = SymmetricKey(size: .bits256)
    let markers = ["org.example.é", "org.example.e\u{301}", ""]
    var expected = [(String, Payload)]()
    try autoreleasepool {
        let vault = try Vault(url: path, key: key)
        func save(_ payload: Payload) throws {
            let id = "body/" + UUID().uuidString
            let bytes = try vault.seal(payload, id: id)
            let copy = try vault.unseal(bytes, at: id, as: Payload.self)
            try expect(copy.matchesStoredBody(payload), "binary body restores all bytes, order, options and labels")
            try mustFail("authenticated body cannot be read under another record ID") {
                _ = try vault.unseal(bytes, at: "body/" + UUID().uuidString, as: Payload.self)
            }
            try vault.transaction { try vault.write(bytes, at: id) }
            expected.append((id, payload))
        }

        for length in [4095, 4096, 4097, 65535, 65536, mebibyte - 1, mebibyte, mebibyte + 1] {
            var bytes = Data(repeating: 0x80, count: length + 2)
            bytes[1] = 0
            bytes[length] = 0xff
            let slice = bytes[1...length]
            try save(Payload([[Flavor(BoardType.png.rawValue, slice)]]))
        }
        for length in [4 * 4096 - 1, 4 * 4096, 100 * 1024, mebibyte - 1, mebibyte] {
            let bodies = [
                [
                    Flavor(BoardType.string.rawValue, Data("one".utf8)),
                    Flavor(BoardType.html.rawValue, Data("<b>one</b>".utf8)),
                ],
                [Flavor(BoardType.rtf.rawValue, Data([0, 0xff]))],
                [Flavor(BoardType.png.rawValue, Data(repeating: 0x7f, count: length - 15))],
            ]
            var body = Payload(bodies, source: markers.first, concealed: true, remote: true)
            body.itemSources = markers
            try expect(
                body.validSources && body.byteCount == length, "representations on both sides of each size boundary")
            try save(body)
        }
    }
    let reopened = try Vault(url: path, key: key)
    for (id, payload) in expected {
        let stored = try unwrap(reopened.get(id, as: Payload.self))
        try expect(stored.matchesStoredBody(payload), "authenticated payload survives a database reopen")
    }
}

@MainActor
func checkDisplayLabels() throws {
    let source = try Library(Vault(key: SymmetricKey(size: .bits256)))
    var p = Preferences()
    try source.insert(Payload(text: "example"), prefs: p)
    var item = try unwrap(source.records.first)
    let size = p.titleLength

    func reference(_ text: String, _ limit: Int) -> String {
        guard limit > 0 else { return "" }
        let piece = text.prefix(limit)
        return piece.endIndex == text.endIndex ? text : String(piece.dropLast()) + "…"
    }
    for value in [
        "", "one", "é", "e\u{301}", "👩🏽‍💻", "שָׁבוּעַ", "مثال", "\r\n", "a\u{200D}b", "🇬🇪🇦🇲",
        "x" + String(repeating: "\u{301}", count: 8192),
    ] {
        for offset in [0, size - 2, size - 1, size, size + 1, 159] {
            let text = String(repeating: "a", count: offset) + value + "b"
            for length in [-1, 0, 1, 2, size - 1, size, size + 1, 159, 160, 161] {
                try expect(text.clipped(length).utf8.elementsEqual(reference(text, length).utf8), "intact graphemes")
            }
            item.title = text
            item.prepareSearch()
            let preview = reference(item.label, size)
            try expect(item.displayTitle(size).utf8.elementsEqual(preview.utf8), "prepared title refreshed")
        }
    }

    var history = [Clip]()
    for (i, kind) in (Kind.allCases + Kind.allCases.reversed()).enumerated() {
        var clip = item
        clip.id = UUID()
        clip.kind = kind
        clip.title = "item \(i) " + String(repeating: "a", count: 500) + " mark"
        clip.indexedText = nil
        clip.prepareSearch()
        history.append(clip)
    }
    var secret = item
    secret.id = UUID()
    secret.title = "hidden-text"
    secret.prepareSearch()
    secret.hidden = true
    let stale = SearchSnapshot(history: [secret], folders: [], snippetIndex: [:], prefs: p)
    let protected = try unwrap(stale.rows(.history).first)
    try expect(protected.title == tr("confidential.item").clipped(size) && protected.content == nil, "hidden label")
    try expect(stale.rows(.history, matching: "hidden", extended: [secret.id]).isEmpty, "no stale full match")
    secret.prepareSearch()
    try expect(secret.searchIndex == nil && secret.displayTitle(size) == protected.title, "forget protected title")
    history.insert(secret, at: 1)
    for length in [1, size, 159, 160, 200, 1000, size] {
        p.titleLength = length
        let snap = SearchSnapshot(history: history, folders: [], snippetIndex: [:], prefs: p)
        for query in ["", "mark", "HTML", "PDF", "rtf mark", Kind.text.name, "без совпадений"] {
            let words = SearchWords(query)
            let wanted = history.filter { $0.matches(words) }
            let actual = snap.rows(.history, matching: query)
            try expect(actual.map(\.pick) == wanted.map { .history($0.id) }, "terms match each kind, order unchanged")
            try expect(
                zip(actual, wanted).allSatisfy { row, clip in
                    row.title.utf8.elementsEqual(reference(clip.label, length).utf8)
                        && row.content == (clip.hidden ? nil : clip.title)
                }, "changing a title preference uses the complete first line")
        }
    }
}
