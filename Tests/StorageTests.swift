import AppKit
import CryptoKit

@MainActor
func checkMigration(_ directory: URL) throws {
    try checkCaptureTransactions(directory)
    try checkFullHistory(directory.appendingPathComponent("full.sqlite"))
    try checkHistoryLayout(directory)
    let path = directory.appendingPathComponent("migration.sqlite")
    let key = SymmetricKey(size: .bits256)
    let shortcut = KeyChord(code: 15, flags: KeyChord.ctrl | KeyChord.opt)
    let item = Snippet(name: "Получатель", text: "секрет в шаблоне {{date}}", macros: true, shortcut: shortcut)
    let other = Snippet(name: "Other", text: "word")
    let parent = Folder(name: "Корень", snippets: [item, other])
    let original = [parent, Folder(name: "Пусто")]
    let limited = directory.appendingPathComponent("page-limit.sqlite")
    let bulky = [
        Folder(
            name: "Big",
            snippets: (0..<100).map {
                Snippet(name: "Item " + String($0), text: String(repeating: "я", count: 2048) + String($0))
            })
    ]
    do {
        let v = try Vault(url: limited, key: key)
        try v.put(bulky, at: "folders")
        let small = try Library(v)
        try v.preventGrowthForTest()
        try mustFail("migration fails when SQLite cannot allocate another page") { try small.confirmLaunch() }
        try expect(
            try v.schema == 1 && small.folders() == bulky && Set(v.keys()) == ["version", "folders"],
            "SQLITE_FULL leaves v1 intact")
        let retrying = try Session(library: small, board: .withUniqueName(), defaults: nil, demo: true)
        try expect(
            retrying.folders == bulky && retrying.message == tr("migration.retry"),
            "a full disk still permits access to the verified old data")
        try retrying.finish()
    }
    let unbounded = try Library(Vault(url: limited, key: key))
    try unbounded.confirmLaunch()
    try expect(try unbounded.folders() == bulky, "reopen and migrate after freeing space")

    let v1 = try Vault(url: path, key: key)
    try v1.put(original, at: "folders")
    let lib = try Library(v1)
    let history = try unwrap(lib.insert(Payload(text: "original"), prefs: Preferences()))
    let bytes = try Data(contentsOf: path)
    let pending = try Session(library: lib, board: .withUniqueName(), defaults: nil, demo: true, startingUpdate: true)
    try expect(try pending.folders == original && Data(contentsOf: path) == bytes, "no migration before handover")
    try pending.finish(forUpdate: true)
    pending.board.releaseGlobally()
    try mustFail("device key is required") { _ = try Vault(url: path, key: SymmetricKey(size: .bits256)) }
    try expect(try Data(contentsOf: path) == bytes, "a missing or incorrect key never destroys data")
    try withFixture(
        path,
        sql: """
            CREATE TRIGGER outOfSpace BEFORE INSERT ON vault WHEN NEW.id = 'version'
            BEGIN SELECT RAISE(FAIL,'disk full'); END;
            """)
    try mustFail("rollback a failure in the middle") { try lib.confirmLaunch() }
    let old = try Vault(url: path, key: key)
    try expect(
        try old.schema == 1 && old.get("folders", as: [Folder].self) == original
            && !old.hasSnippetTable(), "failed migration is still v1")
    try withFixture(path, sql: "DROP TRIGGER outOfSpace")
    let retry = try Library(old)
    try retry.confirmLaunch()
    try retry.confirmLaunch()
    try expect(
        try old.schema == 2 && !old.keys().contains("folders") && retry.folders() == original,
        "migration can be retried and releases the old snapshot")
    var edited = original
    edited[0].snippets[0].text += "!"
    try withFixture(
        path,
        sql: """
            CREATE TRIGGER singleEdit BEFORE INSERT ON vault
            BEGIN SELECT RAISE(FAIL,'metadata write'); END;
            CREATE TRIGGER onlyEditedRow BEFORE INSERT ON snippet_items WHEN NEW.id != 'item/\(item.id.uuidString)'
            BEGIN SELECT RAISE(FAIL,'unrelated write'); END;
            """)
    try retry.saveFolders(edited)
    try expect(try Library(Vault(url: path, key: key)).folders() == edited, "an edit writes one encrypted row only")
    var moved = edited
    moved[1].snippets.append(moved[0].snippets.removeFirst())
    try mustFail("move failure is atomic") { try retry.saveFolders(moved) }
    try expect(try retry.folders() == edited, "failed move leaves persisted order unchanged")
    try withFixture(path, sql: "DROP TRIGGER singleEdit; DROP TRIGGER onlyEditedRow")
    try retry.saveFolders(moved)
    let again = try Library(Vault(url: path, key: key))
    try expect(
        try again.folders() == moved && again.payload(history).text == "original", "move and original data intact")
    let file = try Data(contentsOf: path)
    for value in [parent.name, item.name, item.text] {
        try expect(
            file.range(of: Data(value.utf8)) == nil
                && file.range(
                    of: Data(
                        value.utf16.flatMap {
                            [UInt8(truncatingIfNeeded: $0 >> 8), UInt8(truncatingIfNeeded: $0)]
                        })) == nil,
            "no cleartext snippet metadata")
    }
    try old.write(Data(repeating: 0, count: 48), at: "item/" + item.id.uuidString)
    let bad = try Data(contentsOf: path)
    let recover = try Library(Vault(url: path, key: key))
    try expect(
        recover.recovering && recover.unreadableFolders && recover.records.count == 1, "damaged row enters recovery")
    try mustFail("never overwrite unreadable snippets") { try recover.saveFolders([]) }
    try expect(try Data(contentsOf: path) == bad, "damaged original preserved")
    try checkSnippetBatches(directory.appendingPathComponent("item-batches.sqlite"), key)
    try checkClipBatches(directory.appendingPathComponent("clip-batches.sqlite"), key)
    try checkHistoryTrimming(directory.appendingPathComponent("trimming.sqlite"), key)
}

private func checkHistoryTrimming(_ path: URL, _ key: SymmetricKey) throws {
    let vault = try Vault(url: path, key: key)
    let library = try Library(vault)
    var prefs = Preferences()
    prefs.protect = false
    var ids = [UUID]()
    for i in 0..<7 {
        let id = try unwrap(library.insert(Payload(text: "item \(i)", concealed: i == 3), prefs: prefs))
        if i == 1 || i == 5 { try library.setPinned(true, captureID: id, prefs: prefs) }
        ids.append(id)
    }
    let full = String(repeating: "текст ", count: 2500)
    try library.recognize(ids[0], text: full, prefs: prefs)
    let original = library.records
    let keys = try Set(vault.keys())
    try expect(keys.contains("ocr/" + ids[0].uuidString), "oldest item has separate OCR data")
    prefs.protect = true
    prefs.maxItems = 5
    try withFixture(
        path,
        sql: """
            CREATE TRIGGER rejectOCR BEFORE DELETE ON vault WHEN OLD.id LIKE 'ocr/%'
            BEGIN SELECT RAISE(FAIL,'simulate interrupted trim'); END;
            """)
    try mustFail("trim must roll back a failed removal") { try library.apply(prefs) }
    try expect(
        try library.records == original && Set(vault.keys()) == keys
            && library.fullRecognition(try unwrap(original.last)) == full,
        "failure while trimming preserves prior order, bodies and full OCR")
    try withFixture(path, sql: "DROP TRIGGER rejectOCR")
    try library.apply(prefs)
    let expected = [6, 5, 4, 2, 1].map { ids[$0] }
    let reopened = try Library(Vault(url: path, key: key))
    reopened.sortOnly(prefs.sort)
    let remaining = try vault.keys()
    try expect(
        library.records.map(\.id) == expected && reopened.records.map(\.id) == expected
            && reopened.records.filter(\.isPinned).map(\.id) == [ids[5], ids[1]]
            && !remaining.contains(where: { $0.contains(ids[0].uuidString) || $0.contains(ids[3].uuidString) }),
        "retry keeps pinned copies in order and removes filtered or expired bodies, metadata and OCR")
}

private func checkClipBatches(_ path: URL, _ key: SymmetricKey) throws {
    let v = try Vault(url: path, key: key)
    let lib = try Library(v)
    var prefs = Preferences()
    prefs.maxItems = 200
    prefs.protect = false
    for i in 0..<136 {
        try lib.insert(Payload(text: "Запись \(i)", concealed: i == 42), prefs: prefs)
    }
    let initial = try Library(Vault(url: path, key: key))
    let ids = Set(lib.records.map(\.id))
    try expect(
        !initial.recovering && Set(initial.records.map(\.id)) == ids
            && initial.records.allSatisfy { $0.hidden == ($0.searchIndex == nil) },
        "all metadata restored, concealed copy excluded from index")
    let record = lib.records[65]
    let id = record.id.uuidString
    let body = try lib.payload(record.id)
    try v.write(Data([1, 2, 3]), at: "body/" + id)
    let damagedBody = try Data(contentsOf: path)
    let lazy = try Library(Vault(url: path, key: key))
    try expect(!lazy.recovering && lazy.records.count == ids.count, "startup does not open encrypted bodies")
    try mustFail("detect damaged body on demand") { _ = try lazy.payload(record.id) }
    try expect(
        try lazy.recovering && lazy.records.count == ids.count - 1 && Data(contentsOf: path) == damagedBody,
        "lazy failure keeps every other copy and preserves the file")
    try v.put(body, at: "body/" + id)
    try v.put(lib.records[10], at: "clip/" + id)
    let damagedIndex = try Data(contentsOf: path)
    let fallback = try Library(Vault(url: path, key: key))
    try expect(
        fallback.recovering && fallback.unreadable == 1
            && Set(fallback.records.map(\.id)) == ids.subtracting([record.id])
            && fallback.records.allSatisfy { $0.hidden == ($0.searchIndex == nil) },
        "a single mismatched row falls back to individual recovery")
    try expect(try Data(contentsOf: path) == damagedIndex, "damaged metadata never overwritten")
    try v.put(record, at: "clip/" + id)
    let reopened = try Library(Vault(url: path, key: key))
    try expect(
        try !reopened.recovering && reopened.records.count == ids.count && reopened.payload(record.id) == body,
        "corrected metadata is readable on a fresh open")
}

private func checkSnippetBatches(_ path: URL, _ key: SymmetricKey) throws {
    let v = try Vault(url: path, key: key)
    let lib = try Library(v)
    var items = (0..<540).map { Snippet(name: "Item \($0)", text: "Body \($0)") }
    items[212].text = String(repeating: "я", count: 300_000)
    let folders = [Folder(name: "Batches", snippets: items), Folder(name: "Empty")]
    try lib.confirmLaunch()
    try lib.saveFolders(folders)
    try expect(try Library(Vault(url: path, key: key)).folders() == folders, "batch order, empty and oversized entry")

    func checkDamaged(_ reason: String) throws {
        let bytes = try Data(contentsOf: path)
        let recovered = try Library(Vault(url: path, key: key))
        try expect(recovered.recovering && recovered.unreadableFolders, reason)
        try mustFail("damaged order is read-only") { try recovered.saveFolders([]) }
        try expect(try Data(contentsOf: path) == bytes, "recovery left the damaged data intact")
    }
    let one = SnippetStore.prefix + items[0].id.uuidString
    let last = SnippetStore.prefix + items[539].id.uuidString
    try v.write(v.seal(items[0], id: one), at: last)
    try checkDamaged("ciphertext cannot move between snippet keys")
    try v.put(items[0], at: last)
    try checkDamaged("authenticated but mismatched snippet identifier")
    try v.remove(last)
    try checkDamaged("missing row in the final batch")
    try v.put(items[539], at: last)
    let extra = Snippet(name: "Orphan")
    let orphan = SnippetStore.prefix + extra.id.uuidString
    try v.put(extra, at: orphan)
    try checkDamaged("orphaned snippet row")
    try v.remove(orphan)
    try expect(try Library(Vault(url: path, key: key)).folders() == folders, "retry after all rows are available")

    struct Malformed: Encodable {
        let folder: Folder
        let order: Data
    }
    try v.put(
        [Malformed(folder: Folder(name: "Incomplete"), order: Data(count: 16 * items.count + 1))],
        at: "snippets/order")
    try checkDamaged("invalid byte length in encrypted order")
    try withFixture(path, sql: "DROP TABLE snippet_items")
    try checkDamaged("missing snippet table")
}

@MainActor
func checkFolderTree() throws {
    let hotKey = KeyChord(code: 17, flags: KeyChord.ctrl | KeyChord.opt)
    let root = Folder(name: "Родитель")
    let branch = Folder(name: "Вложенный", parentID: root.id)
    let item = Snippet(name: "Welcome", text: "Добро пожаловать")
    let leaf = Folder(name: "Лист", shortcut: hotKey, snippets: [item], parentID: branch.id)
    let target = Folder(name: "Другое")
    let groups = [root, branch, leaf, target]
    try FolderTree.validate(groups)
    try mustFail("folder cycle") { _ = try FolderTree.moving(root.id, under: leaf.id, in: groups) }
    var broken = groups
    broken[2].parentID = UUID()
    try mustFail("no orphans") { try FolderTree.validate(broken) }
    let xml = try SnippetXML.encode(groups)
    let imported = try SnippetXML.decode(xml)
    try expect(
        zip(imported, groups).allSatisfy {
            $0.id == $1.id && $0.parentID == $1.parentID && $0.shortcut == $1.shortcut && $0.equivalent(to: $1)
        },
        "nested XML keeps relationships and shortcuts while allocating fresh snippet IDs")
    let flat = try SnippetXML.decodeParts(SnippetXML.encodeParts(groups, compatible: true))
    try expect(
        flat.allSatisfy { $0.parentID == nil } && flat[2].snippets.first?.text == item.text
            && flat[2].name == "Родитель / Вложенный / Лист", "Clipy compatible export")
    let combined = FolderMerge(existing: groups, incoming: imported, shortcuts: [:], keepDuplicates: true)
    try combined.validate()
    try expect(
        combined.folders[6].parentID == combined.folders[5].id && combined.folders[6].parentID != branch.id,
        "remap children on duplicate import")
    let skipped = FolderMerge(existing: groups, incoming: imported, shortcuts: [:])
    try expect(skipped.folders == groups && skipped.duplicates == 4, "nested idempotent import")
    let s = try Session(
        library: Library(Vault(key: SymmetricKey(size: .bits256))), board: .withUniqueName(), defaults: nil, demo: true)
    defer { try? s.finish() }
    s.updateFolders(groups)
    let editor = EditorState(s)
    editor.select(leaf.id)
    editor.query = "родитель Welcome"
    try expect(
        editor.visibleSnippets == [item] && s.rows(.folder(root.id), matching: editor.query).count == 1,
        "search by ancestor")
    let menu = NSMenu()
    Menus(s).populate(menu, .snippets)
    try expect(
        menu.item(withTitle: root.name)?.submenu?.item(withTitle: branch.name)?.submenu?.item(withTitle: leaf.name)?
            .submenu?.numberOfItems == 1,
        "hierarchical native submenu")
    editor.changeFolder(root.id) { $0.enabled = false }
    try expect(
        s.snippet(item.id) == nil && s.rows(.snippets).isEmpty && s.shortcutOwner(hotKey, except: "test") == nil,
        "disabled parent masks descendants")
    editor.moveFolder(leaf.id, under: target.id)
    try expect(
        s.snippet(item.id) == item && s.shortcutOwner(hotKey, except: "test") != nil, "move restores nested shortcut")
    editor.removeFolder(leaf.id, moveTo: target.id)
    try expect(s.folders.last?.snippets == [item], "transfer contents before deleting")
    editor.appendFolder(under: target.id)
    try expect(editor.folder?.parentID == target.id, "create a subfolder in the editor")
    editor.changeItem(UUID(), delay: true) { $0.text = "ignored" }
    editor.sortFolders()
    try FolderTree.validate(s.folders)
}

@MainActor
private func checkHistoryLayout(_ directory: URL) throws {
    let path = directory.appendingPathComponent("history-layout.sqlite")
    let key = SymmetricKey(size: .bits256)
    let prefs = Preferences()
    let value = Payload(text: String(repeating: "Transferred", count: 100))
    let text = String(repeating: "строка ", count: 2200)
    let folders = [Folder(name: "Other", snippets: [Snippet(name: "Hello", text: "World")])]
    let id: UUID
    do {
        let v = try Vault(url: path, key: key)
        try expect(try !v.hasLegacyLayout(), "fresh history uses a rowid table")
        let lib = try Library(v)
        try lib.confirmLaunch()
        try lib.saveFolders(folders)
        id = try unwrap(lib.insert(value, prefs: prefs))
        let capture = try unwrap(lib.records.first?.captureID)
        try lib.setPinned(true, captureID: capture, prefs: prefs)
        try lib.organize(.toggle(capture, .tag, "Archive"), prefs: prefs)
        try lib.recognize(id, text: text, prefs: prefs)
        for i in 0..<20 {
            try lib.insert(Payload(text: String(i) + String(repeating: "x", count: 1024)), prefs: prefs)
        }
    }

    // Keep an independent byte-for-byte reference inside each throwaway fixture.
    try withFixture(
        path,
        sql: """
            ALTER TABLE vault RENAME TO original;
            CREATE TABLE vault(id TEXT PRIMARY KEY, data BLOB NOT NULL) WITHOUT ROWID;
            INSERT INTO vault SELECT * FROM original;
            """)
    let snapshot = try Data(contentsOf: path)
    let damaged = directory.appendingPathComponent("layout-corrupt.sqlite")
    try snapshot.write(to: damaged)
    do {
        let v = try Vault(url: path, key: key)
        let lib = try Library(v)
        try lib.optimizeHistory()
        try expect(try v.hasLegacyLayout() && Data(contentsOf: path) == snapshot, "no rebuild before handover")
        try lib.confirmLaunch()
        try lib.switchHistory(memory: true)
        try lib.optimizeHistory()
        try expect(try v.hasLegacyLayout() && Data(contentsOf: path) == snapshot, "volatile mode skips disk history")
        try lib.switchHistory(memory: false)
        var reachedSwap = false
        try mustFail("failure after table swap rolls DDL back") {
            try lib.optimizeHistory {
                reachedSwap = true
                throw Issue.storage
            }
        }
        try expect(
            try reachedSwap && v.hasLegacyLayout() && Data(contentsOf: path) == snapshot, "rollback preserves all bytes"
        )
        try v.preventGrowthForTest()
        try mustFail("history rebuild cannot extend disk") { try lib.optimizeHistory() }
        try expect(try lib.payload(id) == value && Data(contentsOf: path) == snapshot, "full disk preserves original")
    }
    do {
        let v = try Vault(url: path, key: key)
        let lib = try Library(v)
        try lib.confirmLaunch()
        try lib.optimizeHistory()
        try expect(try !v.hasLegacyLayout() && v.schema == 2, "one compatible upgrade after freeing space")
        try withFixture(
            path,
            sql: """
                CREATE TEMP TABLE check_data(ok INT CHECK(ok=1));
                INSERT INTO check_data SELECT NOT EXISTS(SELECT * FROM vault EXCEPT SELECT * FROM original)
                  AND NOT EXISTS(SELECT * FROM original EXCEPT SELECT * FROM vault);
                """)
        let upgraded = try Data(contentsOf: path)
        try lib.optimizeHistory { throw Issue.read }
        try expect(try Data(contentsOf: path) == upgraded, "no repeated migration")
        let reopened = try Library(Vault(url: path, key: key))
        let row = try unwrap(reopened.records.first { $0.id == id })
        try expect(
            try reopened.records.count == 21 && reopened.payload(id) == value && row.isPinned
                && row.tags == ["Archive"] && reopened.fullRecognition(row) == text && reopened.folders() == folders,
            "reopen with pins, tags, OCR and independently stored snippets")
    }
    for prefix in ["body/", "ocr/"] {
        try snapshot.write(to: damaged)
        let v = try Vault(url: damaged, key: key)
        try v.write(Data([0]), at: prefix + id.uuidString)
        let corrupted = try Data(contentsOf: damaged)
        let lib = try Library(v)
        try lib.confirmLaunch()
        try mustFail("failed authentication blocks table migration") { try lib.optimizeHistory() }
        try lib.optimizeHistory()
        try expect(
            try lib.recovering && lib.unreadable == 1 && lib.records.count == 20
                && v.hasLegacyLayout() && Data(contentsOf: damaged) == corrupted, "original protected during recovery")
    }
}

private func checkFullHistory(_ path: URL) throws {
    let key = SymmetricKey(size: .bits256)
    let vault = try Vault(url: path, key: key)
    let lib = try Library(vault)
    var prefs = Preferences()
    prefs.maxItems = 3
    prefs.sort = .created
    try lib.confirmLaunch()
    try lib.apply(prefs)
    let a = try unwrap(lib.insert(Payload(text: "a"), prefs: prefs))
    let b = try unwrap(lib.insert(Payload(text: "b"), prefs: prefs))
    try lib.setPinned(true, captureID: b, prefs: prefs)
    let c = try unwrap(lib.insert(Payload(text: "c"), prefs: prefs))
    let keys = try Set(vault.keys())
    try withFixture(
        path, sql: "CREATE TRIGGER keepOld BEFORE DELETE ON vault BEGIN SELECT RAISE(FAIL,'keep old'); END")
    try mustFail("eviction must commit with the new record") {
        try lib.insert(Payload(text: "d"), prefs: prefs)
    }
    try expect(
        try Set(vault.keys()) == keys && lib.records.map(\.id) == [c, b, a]
            && lib.payload(a).text == "a", "failed eviction keeps the database and order intact")
    try withFixture(path, sql: "DROP TRIGGER keepOld")
    let d = try unwrap(lib.insert(Payload(text: "d"), prefs: prefs))
    try expect(lib.records.map(\.id) == [d, c, b], "evict the unpinned tail")
    let e = try unwrap(lib.insert(Payload(text: "e"), prefs: prefs))
    let disk = try Library(Vault(url: path, key: key))
    try disk.apply(prefs)
    try expect(
        disk.records.map(\.id) == [e, d, b] && disk.records.last?.isPinned == true,
        "pinned tail moves eviction to the preceding record")
    try mustFail("eviction removes the old payload") { _ = try disk.payload(c) }
    try lib.clear()
    prefs.duplicates = .keep
    let body = Payload(text: "same")
    let older = try unwrap(lib.insert(body, prefs: prefs))
    let newer = try unwrap(lib.insert(body, prefs: prefs))
    try lib.touch(older, prefs: prefs)
    prefs.duplicates = .update
    try expect(
        try lib.insert(body, prefs: prefs) == older && lib.records.map(\.id) == [newer, older],
        "merge the most recently used duplicate even in creation order")
    prefs.sort = .used
    try lib.apply(prefs)
    try lib.touch(newer, prefs: prefs)
    try expect(try lib.insert(body, prefs: prefs) == newer, "merge the first match in usage order")
    prefs.duplicates = .ignore
    let untouched = lib.records
    try expect(try lib.insert(body, prefs: prefs) == nil && lib.records == untouched, "ignore leaves ranks unchanged")
    let rich = Payload([body.items[0] + [Flavor(BoardType.html.rawValue, Data("<b>same</b>".utf8))]])
    let group = Payload(body.items + body.items)
    for input in [rich, group] {
        let id = try unwrap(lib.insert(input, prefs: prefs))
        try mustFail("a plain rendition cannot prove delivery of the original copy") {
            _ = try lib.removeForUndo(id, captureID: id, requireUndo: true)
        }
        try expect(try lib.payload(id) == input, "the original representations remain available")
    }
    try lib.clear()
    prefs.duplicates = .keep
    try lib.insert(body, prefs: prefs)
    let remaining = try unwrap(lib.insert(body, prefs: prefs))
    prefs.duplicates = .ignore
    try lib.insert(Payload(text: "one"), prefs: prefs)
    try lib.insert(Payload(text: "two"), prefs: prefs)
    try expect(
        try lib.records.last?.id == remaining && lib.insert(body, prefs: prefs) == nil,
        "eviction of one duplicate leaves the remaining digest indexed")
    try lib.insert(Payload(text: "three"), prefs: prefs)
    try expect(try lib.insert(body, prefs: prefs) != nil, "eviction of the last matching digest permits insertion")
    try expect(try lib.insert(body, prefs: prefs) == nil, "the new copy is indexed immediately")
    try lib.delete(unwrap(lib.records.first?.id))
    try expect(try lib.insert(body, prefs: prefs) != nil, "manual deletion invalidates the digest index")
    try lib.clear()
    try expect(try lib.insert(body, prefs: prefs) != nil, "clearing history invalidates the digest index")
}

private func checkCaptureTransactions(_ directory: URL) throws {
    let path = directory.appendingPathComponent("transactions.sqlite")
    let key = SymmetricKey(size: .bits256)
    var prefs = Preferences()
    prefs.maxItems = 12
    prefs.protect = false
    let vault = try Vault(url: path, key: key)
    let lib = try Library(vault)
    try lib.confirmLaunch()
    try lib.apply(prefs)
    let first = try unwrap(lib.insert(Payload(text: "first"), prefs: prefs))
    let original = try Set(vault.keys())
    try withFixture(
        path,
        sql: """
            CREATE TRIGGER rejectMetadata BEFORE INSERT ON vault WHEN NEW.id LIKE 'clip/%'
            BEGIN SELECT RAISE(FAIL,'simulate failure between writes'); END;
            """)
    try mustFail("metadata failure rolls back the body") {
        try lib.insert(Payload(text: "orphan"), prefs: prefs)
    }
    try expect(
        try Set(vault.keys()) == original && lib.records.map(\.id) == [first], "failed transaction stays invisible")
    try withFixture(path, sql: "DROP TRIGGER rejectMetadata")
    try lib.insert(Payload(text: "second", concealed: true), prefs: prefs)
    try lib.touch(first, prefs: prefs)
    prefs.sort = .created
    try lib.insert(Payload(text: "third"), prefs: prefs)
    try expect(lib.records.map(\.title) == ["third", "", "first"], "sort change invalidates retained ordering")
    prefs.protect = true
    let last = try unwrap(lib.insert(Payload(text: "fourth"), prefs: prefs))
    try expect(lib.records.map(\.title) == ["fourth", "third", "first"], "privacy policy change trims hidden items")
    try lib.setPinned(true, captureID: first, prefs: prefs)
    try mustFail("last-minute pin blocks verified deletion") {
        _ = try lib.removeForUndo(first, captureID: first, requireUndo: true)
    }
    prefs.maxItems = 2
    try lib.insert(Payload(text: "fifth"), prefs: prefs)
    let reloaded = try Library(Vault(url: path, key: key))
    try reloaded.apply(prefs)
    try expect(
        try reloaded.records.map(\.title) == ["fifth", "first"] && reloaded.records.last?.isPinned == true
            && !vault.keys().contains("clip/" + last.uuidString), "retention applies to the committed database")
    prefs.maxItems = 12
    let big = Payload([[Flavor(BoardType.string.rawValue, Data(repeating: 97, count: 4 * mebibyte))]])
    try withFixture(
        path,
        sql: """
            CREATE TRIGGER afterBlob BEFORE INSERT ON vault WHEN NEW.id LIKE 'clip/%'
            BEGIN SELECT RAISE(FAIL,'simulate failure after BLOB write'); END;
            """)
    let priorKeys = try Set(vault.keys())
    try mustFail("large reservation and fill roll back with metadata") {
        try lib.insert(big, prefs: prefs)
    }
    try expect(try Set(vault.keys()) == priorKeys && lib.records.count == 2, "large failure leaves no orphan")
    try withFixture(path, sql: "DROP TRIGGER afterBlob")
    let largeID = try unwrap(lib.insert(big, prefs: prefs))
    var changed = big
    changed.source = "org.example.Another"
    try expect(
        try lib.insert(changed, prefs: prefs) == largeID && lib.payload(largeID) == changed,
        "overwrite the existing row and preserve new origin")
    let disk = try Library(Vault(url: path, key: key))
    try expect(try disk.payload(largeID) == changed, "reopen large encrypted body")
    let content = "سلام 👩🏽‍💻"
    let bytes = Data(String(repeating: content, count: 55000).utf8)
    let group = [Flavor(BoardType.string.rawValue, bytes), Flavor(BoardType.rtf.rawValue, Data("rtf".utf8))]
    let payload = Payload(
        [[Flavor(BoardType.string.rawValue, Data("prefix".utf8))], group],
        source: "org.example.Test", concealed: false, remote: true)
    try expect(payload.byteCount > mebibyte && payload.indexDetails.more, "large groups stay tail-searchable")
    try expect(
        payload.summary == String(payload.text!.prefix(10000)), "bounded group index retains grapheme boundaries")
    for secret in [true, false] {
        var item = payload
        item.concealed = secret
        if secret { item.source = nil }
        let data = try vault.seal(item, id: "test/large")
        try expect(
            try vault.unseal(data, at: "test/large", as: Payload.self) == item, "all large payload fields survive")
        try mustFail("authenticated row binding remains enabled") {
            _ = try vault.unseal(data, at: "test/other", as: Payload.self)
        }
    }
}
