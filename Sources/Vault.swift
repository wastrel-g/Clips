import CryptoKit
import Foundation
import SQLite3
import Security

enum LoginKey {
    static func fetch(allowCreation: Bool, service: String = "dev.wstrl.Clips.storage.v1") throws -> SymmetricKey {
        let identity: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: "local",
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: false,
        ]
        var query = identity
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let bytes = item as? Data, bytes.count == 32 { return SymmetricKey(data: bytes) }
        guard status == errSecItemNotFound && allowCreation else { throw Issue.key }
        var attrs = identity
        let key = SymmetricKey(size: .bits256)
        attrs[kSecAttrLabel as String] = "Clips"
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attrs[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        let result = SecItemAdd(attrs as CFDictionary, nil)
        if result == errSecDuplicateItem { return try fetch(allowCreation: false, service: service) }
        guard result == errSecSuccess else { throw Issue.key }
        return key
    }
}

/// SQLite receives only opaque identifiers and authenticated ciphertext. One serial worker owns the connection.
final class Vault {
    private var db: OpaquePointer?
    private let key: SymmetricKey
    private let encoder = PropertyListEncoder()
    private let decoder = PropertyListDecoder()
    private static let maximumRecordBytes = 140 * mebibyte
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static func local() throws -> Vault {
        let fm = FileManager.default
        let base = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = base.appendingPathComponent("dev.wstrl.Clips", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = dir.appendingPathComponent("library.sqlite")
        let key = try LoginKey.fetch(allowCreation: !fm.fileExists(atPath: url.path))
        return try Vault(url: url, key: key)
    }

    init(url: URL? = nil, key: SymmetricKey) throws {
        self.key = key
        encoder.outputFormat = .binary
        guard
            sqlite3_open_v2(
                url?.path ?? ":memory:", &db,
                SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK
        else { throw Issue.storage }
        sqlite3_busy_timeout(db, 2000)
        try exec(
            "PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; PRAGMA temp_store=MEMORY; PRAGMA secure_delete=ON; PRAGMA auto_vacuum=FULL; PRAGMA cache_size=-1536; CREATE TABLE IF NOT EXISTS vault(id TEXT PRIMARY KEY, data BLOB NOT NULL) WITHOUT ROWID;"
        )
        if let version = try get("version", as: [Int].self) {
            guard version == [1] else { throw Issue.read }
        } else {
            guard try keys().isEmpty else { throw Issue.read }
            try put([1], at: "version")
        }
    }

    deinit { sqlite3_close_v2(db) }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Issue.storage }
    }
    func transaction<T>(_ block: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do {
            let result = try block()
            try exec("COMMIT")
            return result
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }
    private func withStatement<T>(_ sql: String, id: String? = nil, _ body: (OpaquePointer) throws -> T) throws -> T {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw Issue.storage }
        defer { sqlite3_finalize(stmt) }
        if let id, sqlite3_bind_text(stmt, 1, id, -1, transient) != SQLITE_OK { throw Issue.storage }
        return try body(stmt)
    }
    func keys() throws -> [String] {
        try withStatement("SELECT id FROM vault") { stmt in
            var keys = [String]()
            while true {
                switch sqlite3_step(stmt) {
                case SQLITE_DONE: return keys
                case SQLITE_ROW:
                    guard let text = sqlite3_column_text(stmt, 0) else { throw Issue.read }
                    keys.append(String(cString: text))
                default: throw Issue.storage
                }
            }
        }
    }

    func seal<T: Encodable>(_ value: T, id: String) throws -> Data {
        guard
            let encrypted = try AES.GCM.seal(encoder.encode(value), using: key, authenticating: Data(id.utf8)).combined
        else { throw Issue.write }
        guard encrypted.count <= Self.maximumRecordBytes else { throw Issue.tooLarge }
        return encrypted
    }
    func write(_ data: Data, at id: String) throws {
        guard data.count <= Self.maximumRecordBytes else { throw Issue.tooLarge }
        try withStatement(
            "INSERT INTO vault(id,data) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data", id: id
        ) { stmt in
            let code = data.withUnsafeBytes {
                sqlite3_bind_blob64(stmt, 2, $0.baseAddress, UInt64($0.count), transient)
            }
            guard code == SQLITE_OK, sqlite3_step(stmt) == SQLITE_DONE else { throw Issue.storage }
        }
    }
    func put<T: Encodable>(_ value: T, at id: String) throws { try write(seal(value, id: id), at: id) }
    func get<T: Decodable>(_ id: String, as type: T.Type) throws -> T? {
        try withStatement("SELECT data FROM vault WHERE id=?", id: id) { stmt in
            let status = sqlite3_step(stmt)
            if status == SQLITE_DONE { return nil }
            guard status == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { throw Issue.storage }
            let count = Int(sqlite3_column_bytes(stmt, 0))
            guard count > 0 && count <= Self.maximumRecordBytes else { throw Issue.read }
            do {
                let box = try AES.GCM.SealedBox(combined: Data(bytes: bytes, count: count))
                let clear = try AES.GCM.open(box, using: key, authenticating: Data(id.utf8))
                return try decoder.decode(type, from: clear)
            } catch { throw Issue.read }
        }
    }
    func remove(_ id: String) throws {
        try withStatement("DELETE FROM vault WHERE id=?", id: id) { stmt in
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw Issue.storage }
        }
    }
    func clearHistory() throws {
        try exec("DELETE FROM vault WHERE id GLOB 'clip/*' OR id GLOB 'body/*'")
    }
}

final class Library {
    private let vault: Vault
    private(set) var records: [Clip] = []
    private var serial: Int64 = 0

    init(_ vault: Vault) throws {
        self.vault = vault
        let keys = try vault.keys()
        let available = Set(keys)
        for id in keys where id.hasPrefix("clip/") {
            guard var clip = try vault.get(id, as: Clip.self),
                id == "clip/" + clip.id.uuidString,
                available.contains("body/" + clip.id.uuidString)
            else { throw Issue.read }
            serial = max(serial, clip.created, clip.lastUse)
            clip.prepareSearch()
            records.append(clip)
        }
    }
    func folders() throws -> [Folder] { try vault.get("folders", as: [Folder].self) ?? [] }
    func saveFolders(_ folders: [Folder]) throws { try vault.put(folders, at: "folders") }
    func payload(_ id: UUID) throws -> Payload {
        guard let value = try vault.get("body/" + id.uuidString, as: Payload.self) else { throw Issue.missing }
        return value
    }
    private func next() -> Int64 {
        serial += 1
        return serial
    }

    @discardableResult
    func insert(_ body: Payload, prefs: Preferences, date: Date = Date(), thumbnail: Data? = nil) throws -> UUID? {
        guard !body.items.isEmpty, !body.items.contains(where: \.isEmpty), body.byteCount > 0 else { return nil }
        guard !body.concealed || !prefs.protect, !body.remote || !prefs.excludeRemote, !prefs.excludes(body.source)
        else { return nil }
        guard body.byteCount <= prefs.itemSize * mebibyte else { throw Issue.tooLarge }
        let digest = body.fingerprint
        if prefs.duplicates != .keep,
            let old = records.filter({ $0.digest == digest }).max(by: { $0.lastUse < $1.lastUse })
        {
            if prefs.duplicates == .ignore { return nil }
            try touch(old.id, prefs: prefs)
            return old.id
        }
        let order = next()
        var clip = Clip(
            created: order, lastUse: order, date: date, digest: digest, size: 0, title: body.summary,
            kind: body.kind, hidden: body.concealed, source: body.source,
            thumbnail: body.concealed ? nil : thumbnail)
        let key = "body/" + clip.id.uuidString
        let encrypted = try vault.seal(body, id: key)
        clip.size = encrypted.count
        clip.prepareSearch()
        try commit(clip, prefs: prefs, body: encrypted)
        return clip.id
    }

    func touch(_ id: UUID, prefs: Preferences) throws {
        guard var clip = records.first(where: { $0.id == id }) else { throw Issue.missing }
        clip.lastUse = next()
        try commit(clip, prefs: prefs)
    }
    func recognize(_ id: UUID, text: String, prefs: Preferences) throws {
        guard var clip = records.first(where: { $0.id == id }), !clip.hidden, clip.recognized == nil else { return }
        clip.recognized = String(text.prefix(10000))
        clip.prepareSearch()
        try commit(clip, prefs: prefs)
    }
    func apply(_ prefs: Preferences) throws {
        try commit(nil, prefs: prefs)
    }
    func delete(_ id: UUID) throws {
        try vault.transaction { try erase(id) }
        records.removeAll { $0.id == id }
    }
    func clear() throws {
        try vault.transaction { try vault.clearHistory() }
        records = []
    }
    private func erase(_ id: UUID) throws {
        try vault.remove("body/" + id.uuidString)
        try vault.remove("clip/" + id.uuidString)
    }
    private func commit(_ updated: Clip?, prefs: Preferences, body: Data? = nil) throws {
        var next = records
        if let updated {
            if let idx = next.firstIndex(where: { $0.id == updated.id }) {
                next[idx] = updated
            } else {
                next.append(updated)
            }
        }
        next.sort { prefs.sort == .created ? $0.created > $1.created : $0.lastUse > $1.lastUse }
        var total = 0
        var removed = [UUID]()
        var retained = [Clip]()
        for clip in next {
            let fits = retained.count < prefs.maxItems && total + clip.footprint <= prefs.maxSize * mebibyte
            if !fits || (prefs.protect && clip.hidden) {
                removed.append(clip.id)
            } else {
                total += clip.footprint
                retained.append(clip)
            }
        }
        if let updated, removed.contains(updated.id) { throw Issue.tooLarge }
        if updated != nil || !removed.isEmpty {
            try vault.transaction {
                if let clip = updated {
                    if let body { try vault.write(body, at: "body/" + clip.id.uuidString) }
                    try vault.put(clip, at: "clip/" + clip.id.uuidString)
                }
                for id in removed { try erase(id) }
            }
        }
        records = retained
    }
}

extension Clip {
    var footprint: Int {
        size + (thumbnail?.count ?? 0) + (title.utf16.count + (recognized?.utf16.count ?? 0)) * 2 + 1024
    }
}

extension Library {
    /// Append older items in a single transaction. Existing Clips data always keeps its place.
    func importClipy(
        from file: URL, includingHistory: Bool, existing: [Folder], prefs: Preferences
    ) throws -> ClipyTransfer {
        let reader = try ClipyReader(file)
        var merged = existing
        var matched = Set<UUID>()
        for folder in try reader.folders() {
            if let same = existing.first(where: { !matched.contains($0.id) && $0.equivalent(to: folder) }) {
                matched.insert(same.id)
            } else {
                merged.append(folder)
            }
        }
        let total = includingHistory ? try reader.historyCount() : 0
        var seen = Set(records.map(\.digest))
        var bytes = records.reduce(0) { $0 + $1.footprint }
        var appended = [Clip]()
        var last = min(records.map(\.created).min() ?? 1, records.map(\.lastUse).min() ?? 1)
        let maximum = prefs.maxSize * mebibyte
        try vault.transaction {
            try saveFolders(merged)
            if total > 0 {
                try reader.forEachHistory(
                    prefs: prefs, capacity: { self.records.count + appended.count < prefs.maxItems && bytes < maximum }
                ) { body, date, ocr in
                    let digest = body.fingerprint
                    guard !seen.contains(digest), bytes + body.byteCount <= maximum else { return }
                    last -= 1
                    var clip = Clip(
                        created: last, lastUse: last, date: date, digest: digest, size: 0, title: body.summary,
                        kind: body.kind, hidden: false, source: nil, recognized: ocr)
                    let key = "body/" + clip.id.uuidString
                    let sealed = try self.vault.seal(body, id: key)
                    clip.size = sealed.count
                    // Imported file URLs remain references. Never dereference a path from another database.
                    if body.kind == .image, let image = Media.image(body, prefs: prefs) {
                        clip.thumbnail = Media.preview(image)
                    }
                    guard bytes + clip.footprint <= maximum else { return }
                    try self.vault.write(sealed, at: key)
                    try self.vault.put(clip, at: "clip/" + clip.id.uuidString)
                    clip.prepareSearch()
                    appended.append(clip)
                    bytes += clip.footprint
                    seen.insert(digest)
                }
            }
            try reader.verifySnapshot()
        }
        records.append(contentsOf: appended)
        return ClipyTransfer(
            folders: merged, folderCount: merged.count - existing.count, historyCount: appended.count,
            skipped: total - appended.count)
    }
}
