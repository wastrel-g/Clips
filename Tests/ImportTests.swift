import CryptoKit
import Foundation
import SQLite3

func withFixture(_ file: URL, sql: String) throws {
    var db: OpaquePointer?
    guard sqlite3_open(file.path, &db) == SQLITE_OK else { throw Issue.storage }
    defer { sqlite3_close(db) }
    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Issue.read }
}

func checkClipyTransfer(_ dir: URL) throws {
    let source = dir.appendingPathComponent("Макет 1 # & ?.db")
    // Only the columns read by the importer. No user databases are opened.
    try withFixture(
        source,
        sql: """
            CREATE TABLE snippetFolders(id TEXT, "index" INT, title TEXT, isEnabled INT);
            CREATE TABLE snippets(id TEXT, folderID TEXT, "index" INT, title TEXT, content TEXT, isEnabled INT);
            CREATE TABLE pasteboardHistories(id TEXT, createdAt INT, updateAt INT, ocrText TEXT);
            CREATE TABLE pasteboardHistoryAssets(id TEXT, pasteboardHistoryID TEXT, "index" INT, pasteboardType TEXT, data BLOB);
            INSERT INTO snippetFolders VALUES ('b',1,'Second',1),('a',0,'First',0);
            INSERT INTO snippets VALUES ('n','a',0,'Disabled','{{clipboard}}',0),('b2','b',1,'End','body',1),('b1','b',0,'Start','Welcome!',1);
            INSERT INTO pasteboardHistories VALUES ('a',500,601,NULL),('b',501,600,NULL),('c',503,603,NULL),('d',505,605,NULL);
            INSERT INTO pasteboardHistoryAssets VALUES
                ('1','a',0,'public.utf8-plain-text',CAST('alpha' AS BLOB)),
                ('2','b',0,'public.utf8-plain-text',CAST('beta' AS BLOB)),
                ('3','c',0,'public.utf8-plain-text',CAST('secret' AS BLOB)),
                ('4','c',1,'org.nspasteboard.ConcealedType',X''),
                ('5','d',0,'public.utf8-plain-text',X'31'),
                ('6','d',1,'public.utf8-plain-text',X'32'),
                ('7','d',2,'public.rtf',X'32');
            """)
    let original = try Data(contentsOf: source)
    let relativeFile = URL(
        fileURLWithPath: source.lastPathComponent, relativeTo: dir.appendingPathComponent("", isDirectory: true))
    try expect(try ClipyReader(relativeFile).historyCount() == 4, "relative path with reserved URL characters")
    let key = SymmetricKey(size: .bits256)
    let vault = try Vault(key: key)
    let lib = try Library(vault)
    var p = Preferences()
    let ranks = try Library(Vault(key: key))
    try ranks.insert(Payload(text: "local"), prefs: p)
    _ = try ranks.importClipy(from: source, includingHistory: true, existing: [], prefs: p)
    try expect(ranks.records.map(\.title) == ["local", "alpha", "beta"], "import order by last use")
    p.sort = .created
    try ranks.apply(p)
    try expect(ranks.records.map(\.title) == ["local", "beta", "alpha"], "independent imported creation ranks")
    p.sort = .used
    let duplicate = dir.appendingPathComponent("source-copy.db")
    try original.write(to: duplicate)
    let opened = try ClipyReader(duplicate)
    try original.write(to: duplicate, options: .atomic)
    try mustFail("fresh file identity even with identical content") { try opened.verifySnapshot() }
    let checkpointed = dir.appendingPathComponent("checkpointed.sqlite")
    try original.write(to: checkpointed)
    try withFixture(checkpointed, sql: "PRAGMA journal_mode=WAL; PRAGMA wal_checkpoint(TRUNCATE);")
    let standalone = dir.appendingPathComponent("standalone.sqlite")
    try FileManager.default.copyItem(at: checkpointed, to: standalone)
    for url in [checkpointed, standalone] {
        let paths = ["", "-shm", "-wal"].map { url.path + $0 }
        let stamps = paths.map { FileStamp($0) }
        let closed = try ClipyReader(url)
        try expect(try closed.historyCount() == 4 && closed.folders().count == 2, "read a checkpointed WAL database")
        try closed.verifySnapshot()
        try expect(stamps == paths.map { FileStamp($0) }, "WAL snapshot leaves every source file untouched")
    }
    let growing = try ClipyReader(checkpointed)
    let writer = try FileHandle(forWritingTo: checkpointed)
    try writer.seekToEnd()
    try writer.write(contentsOf: Data(repeating: 0, count: 4096))
    try writer.close()
    try expect(try growing.historyCount() == 4, "in-progress reads use the original snapshot")
    try mustFail("source grows without an open journal") { try growing.verifySnapshot() }
    let watch = try ClipyReader(standalone)
    try Data([1]).write(to: URL(fileURLWithPath: standalone.path + "-journal"))
    try mustFail("a journal appearing during import invalidates the snapshot") { try watch.verifySnapshot() }
    let now = try unwrap(lib.insert(Payload(text: "existing"), prefs: p))
    let existing = [Folder(name: "Keep")]
    try lib.saveFolders(existing)
    let first = try lib.importClipy(from: source, includingHistory: false, existing: existing, prefs: p)
    try expect(first.folderCount == 2 && first.historyCount == 0 && lib.records.count == 1, "snippets-only migration")
    try expect(first.folders.map(\.name) == ["Keep", "First", "Second"], "folder order")
    try expect(
        !first.folders[1].enabled && !first.folders[1].snippets[0].enabled && !first.folders[1].snippets[0].macros,
        "retain disabled and literal state")
    try expect(first.folders[2].snippets.map(\.name) == ["Start", "End"], "preserve snippet order")
    p.maxItems = 2
    let withClips = try lib.importClipy(from: source, includingHistory: true, existing: first.folders, prefs: p)
    try expect(
        withClips.folderCount == 0 && withClips.historyCount == 1 && withClips.skipped == 3,
        "repeat with limited capacity")
    try expect(lib.records.first?.id == now && lib.records.last?.title == "alpha", "existing item not displaced")
    p.maxItems = 30
    let more = try lib.importClipy(from: source, includingHistory: true, existing: withClips.folders, prefs: p)
    try expect(more.historyCount == 1 && more.folderCount == 0, "retry after capacity changes")
    let repeated = try lib.importClipy(from: source, includingHistory: true, existing: more.folders, prefs: p)
    try expect(repeated.historyCount == 0 && repeated.folderCount == 0, "idempotent transfer")
    try expect(lib.records.map(\.title) == ["existing", "alpha", "beta"], "concealed and ambiguous items omitted")
    try expect(try Data(contentsOf: source) == original, "source file unchanged")
    let sidecar = URL(fileURLWithPath: source.path + "-wal")
    try Data([1]).write(to: sidecar)
    try mustFail("uncheckpointed database refused") { _ = try ClipyReader(source) }
    try FileManager.default.removeItem(at: sidecar)
    let other = dir.appendingPathComponent("other.db")
    try withFixture(other, sql: "CREATE TABLE dummy(id TEXT)")
    try mustFail("unrelated database refused") { _ = try ClipyReader(other) }
    try withFixture(
        source,
        sql: """
            INSERT INTO snippetFolders VALUES ('c',2,'Must roll back',1);
            INSERT INTO pasteboardHistories VALUES ('bad',0,0,NULL), ('ok',800,800,NULL);
            INSERT INTO pasteboardHistoryAssets VALUES ('8','ok',0,'public.utf8-plain-text',X'41'),('9','bad',0,NULL,X'30');
            """)
    let snapshot = lib.records
    let before = try vault.keys().sorted()
    try mustFail("bad asset rolls back whole import") {
        _ = try lib.importClipy(from: source, includingHistory: true, existing: more.folders, prefs: p)
    }
    try expect(try lib.folders() == more.folders, "no partial folders")
    try expect(try vault.keys().sorted() == before && lib.records == snapshot, "no partial history")
}

func checkBuild(at app: URL, dir: URL) throws {
    let candidate = dir.appendingPathComponent("Clips.app")
    try FileManager.default.copyItem(at: app, to: candidate)
    let id = "dev.wstrl.Clips"
    let latest = try unwrap(ReleaseFile.latest(in: dir, identifier: id, current: 0))
    try expect(latest.build > 0 && latest.url.lastPathComponent == "Clips.app", "signed application is recognized")
    try expect(
        try ReleaseFile.latest(in: dir, identifier: id, current: latest.build) == nil, "ignore the installed build")
    try expect(
        try ReleaseFile.latest(in: dir, identifier: "org.example.other", current: 0) == nil, "ignore a different bundle"
    )
    let incomplete = dir.appendingPathComponent("Partial.app/Contents")
    try FileManager.default.createDirectory(at: incomplete, withIntermediateDirectories: true)
    let info = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
    var values = try unwrap(try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any])
    try expect(
        !InstalledApp.supports("13.6.1", architecture: "x86_64", info: values)
            && InstalledApp.supports("14.0", architecture: "x86_64", info: values), "Intel update gate")
    var candidateInfo = values
    candidateInfo["LSMinimumSystemVersionByArchitecture"] = ["x86_64": "13.0"]
    try expect(
        InstalledApp.supports("13.0", architecture: "x86_64", info: candidateInfo)
            && !InstalledApp.supports("12.6.1", architecture: "x86_64", info: candidateInfo), "Ventura candidate gate")
    try expect(
        InstalledApp.supports("13.0", architecture: "arm64", info: values)
            && !InstalledApp.supports("12.6", architecture: "arm64", info: values), "Apple silicon update gate")
    try expect(
        Set(values["CFBundleLocalizations"] as? [String] ?? []) == Set(Language.supported.map(\.rawValue)),
        "packaged languages")
    for language in Language.supported {
        let path = "Contents/Resources/" + language.rawValue + ".lproj/"
        for file in ["InfoPlist.strings", "Localizable.strings"] {
            try expect(
                FileManager.default.fileExists(atPath: candidate.appendingPathComponent(path + file).path),
                "bundle localization")
        }
    }
    values["CFBundleVersion"] = String(latest.build + 1)
    try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(
        to: incomplete.appendingPathComponent("Info.plist"))
    let scan = try ReleaseFile.scan(in: dir, identifier: id, current: 0)
    try expect(scan.best?.build == latest.build && scan.skipped == 1, "valid release survives incomplete higher build")
    let icon = candidate.appendingPathComponent("Contents/Resources/Clips.icns")
    try Data("invalid".utf8).write(to: icon, options: .atomic)
    try mustFail("detect a changed packaged resource") {
        _ = try ReleaseFile.latest(in: dir, identifier: id, current: 0)
    }
}
