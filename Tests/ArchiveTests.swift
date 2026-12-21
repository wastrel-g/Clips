import AppKit
import CryptoKit

@MainActor
func checkPortableArchive(_ dir: URL) throws {
    let source = dir.appendingPathComponent("source.sqlite")
    let target = dir.appendingPathComponent("other.sqlite")
    let file = dir.appendingPathComponent("пример.clips")
    let key = SymmetricKey(size: .bits256)
    let other = SymmetricKey(size: .bits256)
    let first = try Library(Vault(url: source, key: key))
    try first.confirmLaunch()
    let binding = KeyChord(code: 14, flags: KeyChord.ctrl | KeyChord.shift)
    let phrase = Snippet(name: "Согласие", text: "{{date}}", macros: true, shortcut: binding)
    let root = Folder(name: "Работа")
    let tree = [root, Folder(name: "Получатели", snippets: [phrase], parentID: root.id)]
    try first.saveFolders(tree)
    var prefs = Preferences()
    prefs.language = .uk
    prefs.protect = false
    prefs.theme = .dark
    prefs.panelScale = 4
    prefs.excluded["test.private"] = "ExcludedTitle"
    prefs.updateDirectory = dir.appendingPathComponent("private-token")
    let hidden = "HIDDEN-" + UUID().uuidString
    let content = "Обычная-" + UUID().uuidString
    let pin = "Закрепление-" + UUID().uuidString
    try first.insert(Payload(text: hidden, concealed: true), prefs: prefs)
    var remote = Payload(text: hidden)
    remote.remote = true
    try first.insert(remote, prefs: prefs)
    let tagged = try unwrap(first.insert(Payload(text: content), prefs: prefs))
    let pinned = try unwrap(first.insert(Payload(text: pin), prefs: prefs))
    try first.setPinned(true, captureID: pinned, prefs: prefs)
    try first.organize(.toggle(tagged, .tag, "Год"), prefs: prefs)
    try first.organize(.toggle(tagged, .collection, "Общее"), prefs: prefs)
    try first.organize(.toggle(pinned, .collection, "Общее"), prefs: prefs)
    let filter = SavedFilter(
        name: "Поиск", query: "пример", criteria: HistoryFilter(period: .week, tag: "Год", collection: "Общее"))
    try first.organize(.save(filter), prefs: prefs)
    let external = dir.appendingPathComponent("файл.txt")
    try Data(hidden.utf8).write(to: external)
    try first.insert(
        Payload([
            [
                Flavor(BoardType.fileURL.rawValue, external.dataRepresentation),
                Flavor(BoardType.string.rawValue, Data(hidden.utf8)),
            ]
        ]), prefs: prefs)
    let defaults = try first.archive(parts: ArchivePart.recommended, prefs: prefs, folders: tree)
    try expect(
        defaults.items.count == 2 && defaults.items.allSatisfy { $0.body == nil && $0.pin == nil && $0.date == nil },
        "no pin or history body by default")
    let full = try first.archive(parts: Set(ArchivePart.allCases), prefs: prefs, folders: tree)
    let inspect = try JSONEncoder().encode(full)
    for value in [hidden, "ExcludedTitle", "test.private", "private-token"] {
        try expect(
            inspect.range(of: Data(value.utf8)) == nil
                && inspect.range(of: Data(Data(value.utf8).base64EncodedString().utf8)) == nil,
            "no confidential or device-specific fields")
    }
    try expect(
        full.items.count == 3 && full.items.filter { $0.body?.kind == .files }.first?.body?.items[0].count == 1,
        "file references only")
    let fileRow = try unwrap(first.records.first(where: { $0.kind == .files }))
    try first.organize(.toggle(fileRow.captureID, .tag, "Документы"), prefs: prefs)
    let labels = try first.archive(parts: [.tags], prefs: prefs, folders: tree)
    let folderOnly = try Library(Vault(key: other))
    let finderPayload = Payload([
        [
            Flavor(BoardType.fileURL.rawValue, external.dataRepresentation),
            Flavor(BoardType.string.rawValue, Data("local representation".utf8)),
        ]
    ])
    let finderID = try unwrap(folderOnly.insert(finderPayload, prefs: prefs))
    let overview = try folderOnly.inspectArchive(labels, existing: [], prefs: prefs)
    try expect(overview.unmatched == 1, "tag-only preview matches Finder paths with different representations")
    let labeled = try folderOnly.restoreArchive(
        labels, choice: ArchiveChoice(parts: [.tags]), current: prefs, existing: [])
    try expect(labeled.records.first?.tags == ["Документы"], "reference-only archive restores Finder labels")
    let combined = try folderOnly.restoreArchive(
        full, choice: ArchiveChoice(parts: [.history]), current: prefs, existing: [])
    try expect(
        try combined.added == 1 && combined.records.count == 2 && folderOnly.payload(finderID) == finderPayload,
        "preserve local file representations without a second copy")
    let password = "Mac — " + UUID().uuidString
    let bytes = try ArchiveCipher.seal(full, password: password)
    try bytes.write(to: file, options: .atomic)
    let fresh = try ArchiveCipher.seal(full, password: password)
    try expect(bytes[16..<32] != fresh[16..<32], "random salt")
    try mustFail("wrong password") { _ = try ArchiveCipher.open(bytes, password: password + "!") }
    for i in [8, 17, bytes.count - 1] {
        var damaged = bytes
        damaged[i] ^= 1
        try mustFail("authentication or unknown version") { _ = try ArchiveCipher.open(damaged, password: password) }
    }
    try mustFail("incomplete header") { _ = try ArchiveCipher.open(Data(bytes.prefix(30)), password: password) }
    let archive = try ArchiveCipher.read(from: file, password: password)
    let second = try Library(Vault(url: target, key: other))
    try second.confirmLaunch()
    let local = Preferences()
    let baseline = try unwrap(second.insert(Payload(text: content), prefs: local))
    let before = try Data(contentsOf: target)
    let stats = try second.inspectArchive(archive, existing: [], prefs: local)
    try expect(
        try stats.duplicates == 1 && stats.counts[.pins] == 1 && stats.counts[.history] == 2
            && Data(contentsOf: target) == before, "preview before consent is read-only")
    let choice = ArchiveChoice(parts: archive.parts)
    try withFixture(
        target,
        sql: """
            CREATE TRIGGER failRestore BEFORE INSERT ON vault WHEN NEW.id LIKE 'clip/%'
            BEGIN SELECT RAISE(FAIL,'simulate storage error'); END;
            """)
    try mustFail("late import failure") {
        _ = try second.restoreArchive(archive, choice: choice, current: local, existing: [])
    }
    let aborted = try Library(Vault(url: target, key: other))
    try expect(
        try aborted.records.map(\.id) == [baseline] && aborted.savedFilters.isEmpty && aborted.folders().isEmpty
            && aborted.pendingPresentation() == nil && second.records.count == 1, "all sections rolled back")
    try withFixture(target, sql: "DROP TRIGGER failRestore")
    let result = try second.restoreArchive(archive, choice: choice, current: local, existing: [])
    let imported = try unwrap(result.folders.last?.snippets.first)
    try expect(
        !imported.macros && imported.shortcut == nil && imported.text == phrase.text,
        "no implicit foreign shortcuts or placeholders")
    try expect(
        result.settings.protect && result.settings.updateDirectory == nil && result.settings.theme == .dark
            && result.settings.fontStep == 4 && result.settings.language == .uk, "portable settings only")
    try expect(
        result.added == 2 && result.records.count == 3
            && result.records.first(where: { $0.id == baseline })?.tags == ["Год"], "merge by content")
    let final = try Library(Vault(url: target, key: other))
    try expect(
        try final.folders().last?.parentID == root.id && final.savedFilters == [filter]
            && final.records.filter(\.isPinned).count == 1,
        "other device restores tree, labels, filters and pins")
    let pinRow = try unwrap(final.records.first(where: \.isPinned))
    try expect(
        try final.payload(pinRow.id).text == pin && pinRow.collections == ["Общее"],
        "pin content readable with new device key")
    try mustFail("device keys independent") { _ = try Vault(url: target, key: key) }
    let retry = try final.restoreArchive(archive, choice: choice, current: result.settings, existing: result.folders)
    try expect(
        retry.folders == result.folders && retry.records.count == 3 && retry.added == 0, "repeated merge idempotent")
    let trusted = try final.restoreArchive(
        archive, choice: ArchiveChoice(parts: [.snippets], replace: true, trusted: true),
        current: result.settings, existing: retry.folders)
    try expect(trusted.folders == tree && trusted.records == retry.records, "explicit trust and scoped replacement")
    let replacement = try final.restoreArchive(
        archive, choice: ArchiveChoice(parts: [.history], replace: true),
        current: result.settings, existing: trusted.folders)
    let carried = try unwrap(replacement.records.first { $0.digest == Payload(text: content).fingerprint })
    try expect(
        carried.tags == ["Год"] && carried.collections == ["Общее"]
            && replacement.records.first(where: \.isPinned) == pinRow && replacement.filters == [filter],
        "a selective replacement leaves the other sections intact")
    var invalid = archive
    invalid.folders?[0].parentID = tree.last?.id
    try mustFail("refuse circular folders") { try invalid.validate() }
    invalid = archive
    invalid.items[0].body = Payload(text: "tampered")
    try mustFail("mismatched payload") { try invalid.validate() }
    let profile = "ClipsTests.portable." + UUID().uuidString
    let settings = try unwrap(UserDefaults(suiteName: profile))
    defer { settings.removePersistentDomain(forName: profile) }
    let restored = try Session(library: final, board: .withUniqueName(), defaults: settings, demo: true)
    try expect(
        try restored.prefs.language == .uk && final.pendingPresentation() == nil,
        "crash before preferences flush is recoverable")
    try restored.finish()
    Language.current = .automatic
}
