import AppKit
import CryptoKit

@MainActor
func checkMemoryHistory(_ directory: URL) throws {
    let dir = directory.appendingPathComponent("ephemeral")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("profile.sqlite")
    let key = SymmetricKey(size: .bits256)
    let name = "ClipsTests.privacy." + UUID().uuidString
    let defaults = try unwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let marker = UUID().uuidString
    let disk = try Library(Vault(url: url, key: key))
    let original = try unwrap(disk.insert(Payload(text: "on disk"), prefs: Preferences()))
    try disk.organize(.toggle(original, .tag, "Старое"), prefs: Preferences())
    let saved = SavedFilter(name: "Сохранённое", query: "old", criteria: HistoryFilter(tag: "Старое"))
    try disk.organize(.save(saved), prefs: Preferences())
    let session = try Session(library: disk, board: .withUniqueName(), defaults: defaults, demo: true)
    let folders = [Folder(name: "Шаблоны", snippets: [Snippet(name: "письмо", text: "Здравствуйте!")])]
    session.updateFolders(folders, delay: true)
    try session.setMemoryOnly(true)
    let snapshot = try Data(contentsOf: url)
    try expect(
        session.history.isEmpty && session.memoryOnly && session.folders == folders && session.savedFilters.isEmpty,
        "hidden durable data with shared snippets")
    session.add(Payload(text: marker))
    try drain(session)
    let row = try unwrap(session.history.first)
    session.setPinned(true, captureID: row.captureID)
    session.organize(.toggle(row.captureID, .tag, marker))
    session.organize(.toggle(row.captureID, .collection, marker))
    session.organize(.save(SavedFilter(name: marker, query: marker, criteria: HistoryFilter(tag: marker))))
    session.modify { library in
        try library.recognize(row.id, text: String(repeating: marker, count: 500), prefs: Preferences())
    }
    try drain(session)
    try expect(
        session.savedFilters.first?.query == marker && session.history.first?.ocrBytes != nil
            && session.pinnedCount == 1, "volatile metadata usable")
    try mustFail("no emergency export of volatile records") {
        try session.store.finish { try $0.exportReadable(to: dir.appendingPathComponent("forbidden.sqlite")) }
    }
    session.add(Payload(text: marker + " other"))
    try drain(session)
    let deleted = try unwrap(session.history.first { !$0.isPinned })
    session.delete(deleted.id)
    try drain(session)
    session.beginCollection()
    var writer = BoardMonitor(session.board)
    try writer.write(Payload(text: marker + " queued"), to: session.board)
    session.poll(force: true)
    try expect(session.canUndoDeletion && session.pasteQueue?.total == 1, "ephemeral queue and undo")
    session.add(Payload(text: marker + " pending"))
    try session.setMemoryOnly(false)
    try drain(session)
    try expect(
        session.history.map(\.id) == [original] && session.savedFilters == [saved] && session.capturePending == 0
            && !session.canUndoDeletion && session.pasteQueue == nil, "no stale completion across mode boundary")
    try expect(try Data(contentsOf: url) == snapshot, "no encrypted writes either")
    try session.setMemoryOnly(true)
    session.prefs.maxItems = 2
    session.prefs.clearOnQuit = true
    try drain(session)
    session.add(Payload(text: marker))
    try session.finish(forUpdate: true)
    session.board.releaseGlobally()
    try expect(session.history.isEmpty, "discard temporary data on update")
    let relaunch = try Session(
        library: Library(Vault(url: url, key: key), memoryOnly: true), board: .withUniqueName(), defaults: defaults,
        demo: true)
    try expect(
        relaunch.memoryOnly && relaunch.history.isEmpty && relaunch.savedFilters.isEmpty && relaunch.folders == folders
            && relaunch.prefs.maxItems == Preferences().maxItems && !relaunch.prefs.clearOnQuit,
        "reopened profile has original retention")
    relaunch.add(Payload(text: marker + " restart"))
    try relaunch.finish()
    try expect(
        try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["profile.sqlite"],
        "no recovery or temporary files")
    let opened = try Vault(url: url, key: key)
    let verification = try Library(opened)
    try expect(
        try verification.records.map(\.id) == [original] && verification.payload(original).text == "on disk"
            && verification.records.first?.tags == ["Старое"] && verification.savedFilters == [saved]
            && verification.folders() == folders,
        "decrypted database contains only durable data")
    try expect(
        try !opened.keys().contains(where: { $0.contains(row.id.uuidString) }) && Data(contentsOf: url) == snapshot,
        "no orphaned temporary bodies")
    let prefs = try PropertyListSerialization.data(
        fromPropertyList: defaults.persistentDomain(forName: name) ?? [:], format: .xml, options: 0)
    try expect(
        prefs.range(of: Data(marker.utf8)) == nil && defaults.stringArray(forKey: "clearRetryIDs") == nil,
        "no query or retry IDs in preferences")
    try checkTemporaryArchiveSettings(directory)
}

@MainActor
private func checkTemporaryArchiveSettings(_ directory: URL) throws {
    let url = directory.appendingPathComponent("temporary-settings.sqlite")
    let key = SymmetricKey(size: .bits256)
    let name = "ClipsTests.retention." + UUID().uuidString
    let defaults = try unwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let library = try Library(Vault(url: url, key: key))
    for i in 0..<4 { try library.insert(Payload(text: "original \(i)"), prefs: Preferences()) }
    let ids = library.records.map(\.id)
    let session = try Session(library: library, board: .withUniqueName(), defaults: defaults, demo: true)
    try session.setMemoryOnly(true)
    session.prefs.maxItems = 2
    session.prefs.maxSize = 8
    session.prefs.clearOnQuit = true
    session.prefs.clearEvery = 600
    session.prefs.protect = false
    try drain(session)
    var appearance = Preferences()
    appearance.panelScale = 3
    let archive = PortableArchive(parts: [.settings], settings: PortableSettings(appearance))
    let choice = ArchiveChoice(parts: [.settings], replace: true)
    var imported: Preferences?
    try session.store.finish {
        imported = try $0.restoreArchive(archive, choice: choice, current: session.prefs, existing: []).settings
    }
    session.applyArchiveSettings(try unwrap(imported))
    try expect(
        try session.prefs.fontStep == 3 && session.prefs.maxItems == 2 && session.prefs.clearOnQuit
            && library.pendingPresentation() == nil,
        "archive restores appearance and leaves volatile limits in effect until restart")
    try session.finish()
    let fresh = try Session(
        library: Library(Vault(url: url, key: key), memoryOnly: true), board: .withUniqueName(), defaults: defaults,
        demo: true)
    let p = fresh.prefs
    try expect(
        fresh.memoryOnly && p.fontStep == 3 && p.maxItems == Preferences().maxItems
            && p.maxSize == Preferences().maxSize
            && p.itemSize == Preferences().itemSize && !p.clearOnQuit && p.clearEvery == 0 && p.protect,
        "archive import must not persist temporary retention or weaken privacy after restart")
    try fresh.setMemoryOnly(false)
    try expect(fresh.history.map(\.id) == ids, "all hidden copies remain after archive and restart")
    try fresh.finish()
    let reopened = try Library(Vault(url: url, key: key))
    try expect(reopened.records.count == 4, "temporary clear on quit never clears disk history")
    // A raw library has no display order until Session applies the selected sort policy.
    reopened.sortOnly(p.sort)
    let contents = try reopened.records.map { try reopened.payload($0.id).text }
    try expect(
        reopened.records.map(\.id) == ids && contents == (0..<4).reversed().map { "original \($0)" },
        "all four IDs, bodies and ranks survive quitting after the import")
}

@MainActor
func checkOrganization() throws {
    let vault = try Vault(key: SymmetricKey(size: .bits256))
    let db = try Library(vault)
    let p = Preferences()
    let item = Payload(text: "tagged")
    let id = try unwrap(db.insert(item, prefs: p))
    for value in ["Красный", "Blue"] { try db.organize(.toggle(id, .tag, value), prefs: p) }
    try db.organize(.toggle(id, .collection, "Work"), prefs: p)
    try db.insert(item, prefs: p)
    let clip = try unwrap(db.records.first)
    try expect(
        try clip.tags == ["Красный", "Blue"] && clip.collections == ["Work"]
            && vault.keys().filter { $0.hasPrefix("body/") }.count == 1,
        "labels survive duplicate without copying payload")
    let filter = SavedFilter(
        name: "today", query: "tag", criteria: HistoryFilter(period: .today, tag: "Красный", collection: "Work"))
    try db.organize(.save(filter), prefs: p)
    try db.organize(.rename(.tag, "Красный", "Флаг"), prefs: p)
    try db.organize(.rename(.collection, "Work", nil), prefs: p)
    let reopen = try Library(vault)
    let stored = try unwrap(reopen.savedFilters.first)
    try expect(
        stored.criteria.collection == nil && stored.criteria.tag == "Флаг"
            && stored.criteria.apply(reopen.records).count == 1, "atomic rename and delete update filters")
    let undo = try unwrap(reopen.removeForUndo(id, captureID: clip.captureID))
    try reopen.restore(undo, prefs: p)
    try expect(reopen.records.first?.tags == ["Blue", "Флаг"], "undo includes all labels")
    try reopen.recognize(id, text: String(repeating: "text", count: 3000), prefs: p)
    let removed = try unwrap(reopen.removeForUndo(id, captureID: clip.captureID))
    try reopen.organize(.rename(.tag, "Флаг", "Дом"), prefs: p)
    try reopen.organize(.rename(.tag, "Blue", nil), prefs: p)
    try reopen.clearDerived()
    try reopen.restore(removed, prefs: p)
    let refreshed = try unwrap(reopen.records.first)
    try expect(
        try refreshed.tags == ["Дом"] && refreshed.recognized == nil && refreshed.ocrBytes == nil
            && !vault.keys().contains(where: { $0.hasPrefix("ocr/") }) && reopen.payload(id) == item,
        "undo follows rename, tag removal and clearing of both OCR stores")
    try reopen.organize(.remove(stored.id), prefs: p)
    try expect(reopen.savedFilters.isEmpty && reopen.records.count == 1, "filter deletion never deletes data")
    try mustFail("reject invalid name") { try reopen.organize(.toggle(clip.captureID, .tag, "\n"), prefs: p) }
    try reopen.clear()
    try expect(MarkKind.tag.all(in: reopen.records).isEmpty, "no detached collection payloads")
}
