import AppKit
import SQLite3
import UniformTypeIdentifiers

struct ClipyTransfer {
    let folders: [Folder]
    let folderCount: Int
    let historyCount: Int
    let skipped: Int
}

/// Always obtain new stat information, even for an NSURL whose resource values were cached.
struct FileStamp: Equatable, Hashable, Sendable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let modified, changed: [Int]
    init?(_ path: String) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        self.init(info)
    }
    init?(descriptor: Int32) {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return nil }
        self.init(info)
    }
    private init?(_ info: stat) {
        guard (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
        changed = [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
    }
}

/// Reader for the public SQLite schema of Clipy 1.4. The user explicitly chooses a closed database.
final class ClipyReader {
    private var db: OpaquePointer?
    private var temporary: URL?
    private let file: URL
    private let stamp: FileStamp
    private let sidecars: [FileStamp?]
    private static let journals = ["-wal", "-journal", "-shm"]

    private static func checkJournals(_ file: URL) throws -> [FileStamp?] {
        try journals.map { suffix in
            let path = file.path + suffix
            if !FileManager.default.fileExists(atPath: path) { return nil }
            // Shared-memory bookkeeping can remain after a WAL has been fully checkpointed.
            guard let stamp = FileStamp(path), suffix == "-shm" || stamp.size == 0 else { throw Issue.importOpen }
            return stamp
        }
    }

    private static func usesWAL(_ url: URL) throws -> Bool {
        let header = try FileHandle(forReadingFrom: url)
        defer { try? header.close() }
        guard let data = try header.read(upToCount: 20), data.count == 20 else { throw Issue.importFile }
        return data[18] == 2 || data[19] == 2
    }

    init(_ selectedFile: URL) throws {
        let url = selectedFile.absoluteURL
        file = url
        guard url.isFileURL, let stamp = FileStamp(url.path), stamp.size > 0 else { throw Issue.importFile }
        self.stamp = stamp
        self.sidecars = try Self.checkJournals(url)
        try verifySnapshot()
        let wal = try Self.usesWAL(url)
        let fs = FileManager.default
        var snapshot = url
        if wal {
            // A direct read of a WAL database may need to create or modify sidecar files.
            // Keep the private checkpointed snapshot until the last SQLite read finishes.
            let folder = fs.temporaryDirectory.appendingPathComponent(
                "Clips-Import-" + UUID().uuidString, isDirectory: true)
            try fs.createDirectory(
                at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            temporary = folder
            snapshot = folder.appendingPathComponent("snapshot.sqlite")
            try fs.copyItem(at: url, to: snapshot)
            guard FileStamp(snapshot.path)?.size == stamp.size else { throw Issue.importOpen }
            try verifySnapshot()
        }
        guard var link = URLComponents(url: snapshot, resolvingAgainstBaseURL: false) else { throw Issue.importFile }
        var options = [URLQueryItem(name: "mode", value: "ro")]
        if wal { options.append(URLQueryItem(name: "immutable", value: "1")) }
        link.queryItems = options
        guard let uri = link.string,
            sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
            sqlite3_db_readonly(db, "main") == 1
        else { throw Issue.importFile }
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, Int32(140 * mebibyte))
        guard
            sqlite3_exec(
                db, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; PRAGMA temp_store=MEMORY; BEGIN", nil, nil, nil)
                == SQLITE_OK
        else { throw Issue.importFile }
        var tables = Set<String>()
        try rows(
            "SELECT name FROM sqlite_schema WHERE type='table' AND name IN ('snippetFolders','snippets','pasteboardHistories','pasteboardHistoryAssets')"
        ) { stmt in
            tables.insert(try self.text(stmt, 0, maximum: 64))
        }
        guard tables.count == 4 else { throw Issue.importFile }
        try verifySnapshot()
    }
    deinit {
        sqlite3_close_v2(db)
        if let temporary { try? FileManager.default.removeItem(at: temporary) }
    }

    func verifySnapshot() throws {
        guard FileStamp(file.path) == stamp, try Self.checkJournals(file) == sidecars else { throw Issue.importOpen }
    }

    private func rows(_ sql: String, binding: String? = nil, _ body: (OpaquePointer) throws -> Void) throws {
        var handle: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &handle, nil) == SQLITE_OK, let handle else { throw Issue.importFile }
        defer { sqlite3_finalize(handle) }
        if let binding {
            guard
                sqlite3_bind_text(handle, 1, binding, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                    == SQLITE_OK
            else { throw Issue.importFile }
        }
        while true {
            switch sqlite3_step(handle) {
            case SQLITE_DONE: return
            case SQLITE_ROW: try body(handle)
            default: throw Issue.importFile
            }
        }
    }
    private func text(_ statement: OpaquePointer, _ index: Int32, maximum: Int = mebibyte) throws -> String {
        guard sqlite3_column_type(statement, index) == SQLITE_TEXT,
            let bytes = sqlite3_column_text(statement, index)
        else { throw Issue.importFile }
        let count = Int(sqlite3_column_bytes(statement, index))
        guard count <= maximum else { throw Issue.tooLarge }
        let raw = UnsafeBufferPointer(start: bytes, count: count)
        guard let string = String(bytes: raw, encoding: .utf8), !string.contains("\0") else { throw Issue.importFile }
        return string
    }

    func folders() throws -> [Folder] {
        var output = [Folder]()
        var total = 0
        var size = 0
        try rows(#"SELECT id,title,isEnabled FROM snippetFolders ORDER BY "index",id LIMIT 1001"#) { row in
            let key = try self.text(row, 0, maximum: 256)
            let title = try self.text(row, 1, maximum: 8192)
            var folder = Folder(name: title, enabled: sqlite3_column_int(row, 2) != 0)
            size += title.utf8.count
            guard output.count < 1000, size <= SnippetXML.maxBytes else { throw Issue.tooLarge }
            try self.rows(
                #"SELECT title,content,isEnabled FROM snippets WHERE folderID=? ORDER BY "index",id LIMIT 10001"#,
                binding: key
            ) { item in
                let name = try self.text(item, 0, maximum: 8192)
                let value = try self.text(item, 1)
                total += 1
                size += name.utf8.count + value.utf8.count
                guard total <= 10000, size <= SnippetXML.maxBytes else { throw Issue.tooLarge }
                folder.snippets.append(Snippet(name: name, text: value, enabled: sqlite3_column_int(item, 2) != 0))
            }
            output.append(folder)
        }
        return output
    }

    func historyCount() throws -> Int {
        var total = 0
        try rows("SELECT COUNT(*) FROM pasteboardHistories") { total = Int(sqlite3_column_int64($0, 0)) }
        return total
    }

    func forEachHistory(
        prefs: Preferences, capacity: () -> Bool, _ consume: (Payload, Date, Int64, Int64, String?) throws -> Void
    ) throws {
        let order = prefs.sort == .created ? "createdAt" : "updateAt"
        try rows(
            "SELECT id, createdAt, ocrText, updateAt FROM pasteboardHistories ORDER BY \(order) DESC, id LIMIT 1000"
        ) {
            row in
            guard capacity() else { return }
            try autoreleasepool {
                let key = try self.text(row, 0, maximum: 256)
                guard let body = try self.payload(key, prefs: prefs) else { return }
                let timestamp = sqlite3_column_int64(row, 1)
                let stamp =
                    (0...253_402_300_799).contains(timestamp) ? Date(timeIntervalSince1970: Double(timestamp)) : Date()
                var ocr: String?
                if prefs.ocr, prefs.enabled.contains(.image), body.kind == .image || body.kind == .files,
                    sqlite3_column_type(row, 2) == SQLITE_TEXT
                {
                    ocr = String(try self.text(row, 2).prefix(10000))
                }
                try consume(body, stamp, timestamp, sqlite3_column_int64(row, 3), ocr)
            }
        }
    }

    private func payload(_ id: String, prefs: Preferences) throws -> Payload? {
        var values = [Flavor]()
        var all = Set<BoardType>()
        var bytes = 0
        var entries = 0
        var omitted = false
        let query =
            #"SELECT pasteboardType,data FROM pasteboardHistoryAssets WHERE pasteboardHistoryID=? ORDER BY "index",id LIMIT 1001"#
        try rows(query, binding: id) { row in
            entries += 1
            let type = BoardType(try self.text(row, 0, maximum: 256))
            all.insert(type)
            guard let kind = type.kind, prefs.enabled.contains(kind) else { return }
            let count = Int(sqlite3_column_bytes(row, 1))
            bytes += count
            guard count > 0, bytes <= prefs.itemSize * mebibyte, let raw = sqlite3_column_blob(row, 1) else {
                omitted = true
                return
            }
            let data = Data(bytes: raw, count: count)
            if type == .legacyFiles {
                guard let paths = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String],
                    paths.count <= 1000, paths.allSatisfy({ $0.hasPrefix("/") })
                else {
                    omitted = true
                    return
                }
                values += paths.map { Flavor(BoardType.fileURL.rawValue, URL(fileURLWithPath: $0).dataRepresentation) }
            } else {
                values.append(Flavor(type.canonical.rawValue, data))
            }
        }
        guard !omitted, entries <= 1000, !values.isEmpty, values.count <= 1000,
            !all.contains(.secret), !all.contains(BoardType("com.agilebits.onepassword")),
            prefs.accepts(all, active: nil, previous: nil, sources: [])
        else { return nil }
        let kinds = Set(values.map(\.type))
        let remote = all.contains(.remote)
        if remote && kinds.contains(BoardType.fileURL.rawValue) { return nil }
        // Earlier Clipy records lack item indices. Repeated mixed types cannot be paired safely.
        guard kinds.count == 1 || kinds.count == values.count else { return nil }
        let groups = kinds.count == 1 ? values.map { [$0] } : [values]
        let payload = Payload(groups, remote: remote)
        return payload.byteCount <= prefs.itemSize * mebibyte ? payload : nil
    }
}

extension Folder {
    func equivalent(to other: Folder) -> Bool {
        guard name.utf8.elementsEqual(other.name.utf8), enabled == other.enabled, snippets.count == other.snippets.count
        else { return false }
        return zip(snippets, other.snippets).allSatisfy {
            $0.name.utf8.elementsEqual($1.name.utf8) && $0.enabled == $1.enabled
                && $0.text.utf8.elementsEqual($1.text.utf8) && $0.macros == $1.macros && $0.shortcut == $1.shortcut
        }
    }
}
