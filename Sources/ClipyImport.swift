import AppKit
import SQLite3
import UniformTypeIdentifiers

struct ClipyTransfer {
    let folders: [Folder]
    let folderCount: Int
    let historyCount: Int
    let skipped: Int
}

/// Reader for the public SQLite schema of Clipy 1.4. The user explicitly chooses a closed database.
final class ClipyReader {
    private var db: OpaquePointer?
    private let file: URL
    private let originalSize: Int
    private let originalDate: Date

    init(_ selectedFile: URL) throws {
        let url = selectedFile.absoluteURL
        file = url
        guard url.isFileURL,
            let info = try? url.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
            ]),
            info.isRegularFile == true, info.isSymbolicLink != true,
            let size = info.fileSize, size > 0, let date = info.contentModificationDate
        else { throw Issue.importFile }
        originalSize = size
        originalDate = date
        try verifySnapshot()
        guard var link = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw Issue.importFile }
        link.queryItems = [URLQueryItem(name: "mode", value: "ro"), URLQueryItem(name: "immutable", value: "1")]
        guard let uri = link.string,
            sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
            sqlite3_db_readonly(db, "main") == 1
        else { throw Issue.importFile }
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, Int32(140 * mebibyte))
        guard
            sqlite3_exec(db, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; PRAGMA temp_store=MEMORY", nil, nil, nil)
                == SQLITE_OK
        else { throw Issue.importFile }
        var tables = Set<String>()
        try rows(
            "SELECT name FROM sqlite_schema WHERE type='table' AND name IN ('snippetFolders','snippets','pasteboardHistories','pasteboardHistoryAssets')"
        ) { stmt in
            tables.insert(try self.text(stmt, 0, maximum: 64))
        }
        guard tables.count == 4 else { throw Issue.importFile }
    }
    deinit { sqlite3_close_v2(db) }

    func verifySnapshot() throws {
        let properties = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard properties?.fileSize == originalSize, properties?.contentModificationDate == originalDate else {
            throw Issue.importOpen
        }
        for suffix in ["-wal", "-journal"] {
            let path = file.path + suffix
            if FileManager.default.fileExists(atPath: path) {
                guard let info = try? FileManager.default.attributesOfItem(atPath: path),
                    info[.size] as? Int == 0
                else { throw Issue.importOpen }
            }
        }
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
        prefs: Preferences, capacity: () -> Bool, _ consume: (Payload, Date, String?) throws -> Void
    ) throws {
        let order = prefs.sort == .created ? "createdAt" : "updateAt"
        try rows("SELECT id, createdAt, ocrText FROM pasteboardHistories ORDER BY \(order) DESC, id LIMIT 1000") {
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
                try consume(body, stamp, ocr)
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
            bytes += count + 64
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
        guard name == other.name, enabled == other.enabled, snippets.count == other.snippets.count else { return false }
        return zip(snippets, other.snippets).allSatisfy {
            $0.name == $1.name && $0.enabled == $1.enabled && $0.text == $1.text && $0.macros == $1.macros
        }
    }
}
