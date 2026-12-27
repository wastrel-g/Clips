import CryptoKit
import Darwin
import Foundation
import SQLite3
import Security
import os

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
    private let location: URL?
    private(set) var readOnly = false
    private(set) var schema = 1
    func didActivateSnippets() { schema = 2 }
    private let encoder = PropertyListEncoder()
    private let decoder = PropertyListDecoder()
    private var statements = [String: OpaquePointer]()
    static let maximumRecordBytes = 140 * mebibyte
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
        location = url
        let existing = url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        encoder.outputFormat = .binary
        guard
            sqlite3_open_v2(
                url?.path ?? ":memory:", &db,
                SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK
        else { throw Issue.storage }
        sqlite3_busy_timeout(db, 2000)
        try exec("PRAGMA synchronous=FULL; PRAGMA temp_store=MEMORY; PRAGMA secure_delete=ON; PRAGMA cache_size=-1536")
        if existing {
            guard let versions = try get("version", as: [Int].self), versions == [1] || versions == [2] else {
                throw Issue.read
            }
            schema = versions[0]
        } else {
            try exec(
                "PRAGMA journal_mode=DELETE; PRAGMA auto_vacuum=FULL; CREATE TABLE vault\(Self.columns);"
            )
            try put([1], at: "version")
        }
    }

    func protectOriginal() throws {
        try exec("PRAGMA query_only=ON")
        readOnly = true
    }
    func exportVerified(_ records: [Clip], folders: [Folder], filters: [SavedFilter] = [], to target: URL) throws {
        guard target.isFileURL, !FileManager.default.fileExists(atPath: target.path),
            location?.standardizedFileURL != target.standardizedFileURL
        else { throw Issue.storage }
        let stage = target.deletingLastPathComponent().appendingPathComponent(".Clips-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: stage) }
        let backup = try Vault(url: stage, key: key)
        try backup.transaction {
            try backup.put(folders, at: "folders")
            if !filters.isEmpty { try backup.put(filters, at: "filters") }
            for item in records {
                let key = "body/" + item.id.uuidString
                guard let payload = try get(key, as: Payload.self), payload.validSources,
                    payload.fingerprint == item.digest
                else {
                    throw Issue.read
                }
                try backup.put(payload, at: key)
                if item.ocrBytes != nil {
                    let reference = "ocr/" + item.id.uuidString
                    guard let text = try get(reference, as: [String].self), text.count == 1 else { throw Issue.read }
                    try backup.put(text, at: reference)
                }
                try backup.put(item, at: "clip/" + item.id.uuidString)
            }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stage.path)
        try FileManager.default.moveItem(at: stage, to: target)
    }

    deinit {
        for statement in statements.values { sqlite3_finalize(statement) }
        sqlite3_close_v2(db)
    }

    // Only the live, local store can use sidecars. Keep exports standalone
    // and leave the retiring process's file untouched until handover.
    private var preparedForHistory = false
    fileprivate func prepareForHistoryWrite() throws {
        guard !preparedForHistory, location != nil, !readOnly else { return }
        try exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA journal_size_limit=4194304")
        preparedForHistory = true
    }

    fileprivate func trimLargeJournal() {
        guard preparedForHistory else { return }
        // A single large transaction can exceed the WAL reuse limit until
        // the next write. Never wait for another reader or retry a commit.
        sqlite3_busy_timeout(db, 0)
        defer { sqlite3_busy_timeout(db, 2000) }
        sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
    }

    #if CLIPS_TESTS
        func preventGrowthForTest() throws {
            // SQLite clamps this value to the current page count. Filling the
            // test database now exercises SQLITE_FULL without filling the disk.
            try exec("PRAGMA max_page_count=1")
        }
    #endif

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
        // A single store queue owns these fixed, parameterized statements.
        // Check a statement out so nested reads never reuse an active cursor.
        var prepared = statements.removeValue(forKey: sql)
        if prepared == nil, sqlite3_prepare_v2(db, sql, -1, &prepared, nil) != SQLITE_OK { throw Issue.storage }
        guard let stmt = prepared else { throw Issue.storage }
        defer {
            if id != nil, sqlite3_reset(stmt) == SQLITE_OK, sqlite3_clear_bindings(stmt) == SQLITE_OK,
                statements[sql] == nil
            {
                statements[sql] = stmt
            } else {
                sqlite3_finalize(stmt)
            }
        }
        if let id, sqlite3_bind_text(stmt, 1, id, -1, transient) != SQLITE_OK { throw Issue.storage }
        return try body(stmt)
    }
    // A WITHOUT ROWID index puts many common 1 KiB values on separate
    // overflow pages. Keep only the opaque identifier in the primary index.
    private static let columns = "(id TEXT NOT NULL PRIMARY KEY, data BLOB NOT NULL)"

    func hasLegacyLayout() throws -> Bool {
        try withStatement("SELECT sql FROM sqlite_master WHERE type='table' AND name='vault'") { stmt in
            guard sqlite3_step(stmt) == SQLITE_ROW, let sql = sqlite3_column_text(stmt, 0) else { throw Issue.storage }
            // Only rewrite the exact layout produced by older releases.
            return String(cString: sql).replacingOccurrences(of: "\"", with: "")
                == "CREATE TABLE vault(id TEXT PRIMARY KEY, data BLOB NOT NULL) WITHOUT ROWID"
        }
    }

    /// Keep the logical schema, key, IDs and every encrypted byte. DDL and
    /// verification share the same transaction, including the final swap.
    fileprivate func repack(verify: () throws -> Void, beforeCommit: () throws -> Void) throws {
        guard !readOnly, try hasLegacyLayout() else { return }
        try transaction {
            guard try hasLegacyLayout() else { return }
            try withStatement("SELECT 1 FROM sqlite_master WHERE tbl_name='vault' AND type!='table' LIMIT 1") {
                guard sqlite3_step($0) == SQLITE_DONE else { throw Issue.storage }
            }
            try verify()
            try exec("CREATE TABLE vault_new\(Self.columns)")
            try exec("INSERT INTO vault_new(id,data) SELECT id,data FROM vault")
            try withStatement(
                """
                SELECT 1 WHERE (SELECT count(*) FROM vault) != (SELECT count(*) FROM vault_new)
                    OR EXISTS (SELECT 1 FROM vault v LEFT JOIN vault_new n ON n.id=v.id
                               WHERE n.data IS NULL OR n.data!=v.data)
                """
            ) {
                guard sqlite3_step($0) == SQLITE_DONE else { throw Issue.storage }
            }
            try exec("DROP TABLE vault; ALTER TABLE vault_new RENAME TO vault")
            try beforeCommit()
        }
    }

    func createSnippetTable() throws {
        try exec("CREATE TABLE snippet_items\(Self.columns)")
    }

    func hasSnippetTable() throws -> Bool {
        try withStatement("SELECT 1 FROM sqlite_master WHERE type='table' AND name='snippet_items'") { stmt in
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: return true
            case SQLITE_DONE: return false
            default: throw Issue.storage
            }
        }
    }

    private func table(for id: String) -> String {
        id.hasPrefix(SnippetStore.prefix) ? "snippet_items" : "vault"
    }

    // Only the main table. Snippet identity and completeness are checked
    // separately during the single full scan of snippet_items.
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
        if let payload = value as? Payload {
            let count = payload.byteCount
            if count >= mebibyte { return try sealLargePayload(payload, id: id) }
            // The object graph pays for itself on substantial data. Keep
            // Codable for small entries and groups with many tiny flavors.
            if count >= 4096, payload.items.reduce(0, { $0 + $1.count }) <= count / 4096 {
                let bytes = try PropertyListSerialization.data(
                    fromPropertyList: Self.binaryBody(payload), format: .binary, options: 0)
                return try encrypt(bytes, id: id)
            }
        }
        return try encrypt(encoder.encode(value), id: id)
    }

    // Same binary property list and authenticated envelope as older clients.
    // Give CF a bounded anonymous buffer instead of growing a second copy of
    // the whole payload. No file is created, even for an in-memory library.
    private func sealLargePayload(_ payload: Payload, id: String) throws -> Data {
        let length = payload.byteCount
        guard length < Self.maximumRecordBytes else { throw Issue.tooLarge }
        // A group can have a distinct origin per item. These strings are
        // metadata, outside byteCount. Binary plists can store them as UTF-16.
        let origins = payload.itemSources?.reduce(0) { $0 + 2 * $1.utf16.count } ?? 0
        let capacity = min(Self.maximumRecordBytes, length + mebibyte + origins)
        guard let raw = mmap(nil, capacity, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0), raw != MAP_FAILED
        else { throw Issue.tooBusy }
        defer { munmap(raw, capacity) }
        let properties = Self.binaryBody(payload)
        guard let stream = CFWriteStreamCreateWithBuffer(nil, raw.assumingMemoryBound(to: UInt8.self), capacity),
            CFWriteStreamOpen(stream)
        else { throw Issue.write }
        let size = CFPropertyListWrite(properties as NSDictionary, stream, .binaryFormat_v1_0, 0, nil)
        CFWriteStreamClose(stream)
        guard size > 0, size <= capacity else { throw Issue.tooLarge }
        return try encrypt(Data(bytesNoCopy: raw, count: size, deallocator: .none), id: id)
    }

    // Both binary plist writers must preserve the Payload and Flavor schema,
    // including the exact per-item source strings. Only the buffer differs.
    private static func binaryBody(_ payload: Payload) -> [String: Any] {
        let entries = payload.items.map { group in
            group.map { ["type": $0.type as NSString, "bytes": $0.bytes as NSData] as NSDictionary }
        }
        var properties: [String: Any] = [
            "items": entries, "concealed": payload.concealed, "remote": payload.remote,
        ]
        if let source = payload.source { properties["source"] = source }
        if let origins = payload.itemSources { properties["itemSources"] = origins }
        return properties
    }

    private func encrypt(_ plaintext: Data, id: String) throws -> Data {
        guard
            let encrypted = try AES.GCM.seal(plaintext, using: key, authenticating: Data(id.utf8)).combined
        else { throw Issue.write }
        guard encrypted.count <= Self.maximumRecordBytes else { throw Issue.tooLarge }
        return encrypted
    }
    // Keep an oversized encrypted body out of SQLite's contiguous record
    // buffer. Both the reservation and the fill belong to the same transaction.
    private func writeLargeBody(_ data: Data, at id: String) throws {
        let row: sqlite3_int64 = try withStatement(
            "INSERT INTO vault(id,data) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data RETURNING rowid",
            id: id
        ) { statement in
            guard sqlite3_bind_zeroblob64(statement, 2, UInt64(data.count)) == SQLITE_OK,
                sqlite3_step(statement) == SQLITE_ROW
            else { throw Issue.storage }
            let row = sqlite3_column_int64(statement, 0)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw Issue.storage }
            return row
        }
        var handle: OpaquePointer?
        guard sqlite3_blob_open(db, "main", "vault", "data", row, 1, &handle) == SQLITE_OK, let handle else {
            throw Issue.storage
        }
        let status = data.withUnsafeBytes { sqlite3_blob_write(handle, $0.baseAddress, Int32($0.count), 0) }
        guard sqlite3_blob_close(handle) == SQLITE_OK, status == SQLITE_OK else { throw Issue.storage }
    }
    func write(_ data: Data, at id: String) throws {
        guard data.count <= Self.maximumRecordBytes else { throw Issue.tooLarge }
        if preparedForHistory, data.count >= 4 * mebibyte, id.hasPrefix("body/"),
            sqlite3_get_autocommit(db) == 0, try !hasLegacyLayout()
        {
            return try writeLargeBody(data, at: id)
        }
        try withStatement(
            "INSERT INTO \(table(for: id))(id,data) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data",
            id: id
        ) { stmt in
            // SQLite borrows the bytes only through step. Release the binding
            // before leaving the Data lifetime, including on an IO failure.
            try data.withUnsafeBytes {
                defer { sqlite3_clear_bindings(stmt) }
                guard sqlite3_bind_blob64(stmt, 2, $0.baseAddress, UInt64($0.count), nil) == SQLITE_OK,
                    sqlite3_step(stmt) == SQLITE_DONE
                else { throw Issue.storage }
            }
        }
    }
    func put<T: Encodable>(_ value: T, at id: String) throws { try write(seal(value, id: id), at: id) }
    func get<T: Decodable>(_ id: String, as type: T.Type) throws -> T? {
        try withStatement("SELECT data FROM \(table(for: id)) WHERE id=?", id: id) { stmt in
            let status = sqlite3_step(stmt)
            if status == SQLITE_DONE { return nil }
            guard status == SQLITE_ROW else { throw Issue.storage }
            let count = Int(sqlite3_column_bytes(stmt, 0))
            guard count > 0 && count <= Self.maximumRecordBytes, let bytes = sqlite3_column_blob(stmt, 0) else {
                throw Issue.read
            }
            // open returns independently owned plaintext. No borrowed SQLite
            // bytes may escape this statement or be passed to async readers.
            let sealed = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes), count: count, deallocator: .none)
            do { return try unseal(sealed, at: id, as: type) } catch { throw Issue.read }
        }
    }
    func unseal<T: Decodable>(_ data: Data, at id: String, as type: T.Type) throws -> T {
        try decoder.decode(type, from: Self.open(data, at: id, with: key))
    }

    private static func open(_ data: Data, at id: String, with key: SymmetricKey) throws -> Data {
        let box = try AES.GCM.SealedBox(combined: data)
        return try AES.GCM.open(box, using: key, authenticating: Data(id.utf8))
    }

    func readSnippets(expected: Int) throws -> [UUID: Snippet] {
        try readRows("SELECT id,data FROM snippet_items", expected: expected) { id, bytes in
            guard let item = try? PropertyListDecoder().decode(Snippet.self, from: bytes),
                id == SnippetStore.prefix + item.id.uuidString
            else { return nil }
            return (item.id, item)
        }
    }

    /// Only encrypted metadata. No clipboard bodies or full OCR are opened for indexing.
    func readClipIndex(expected: Int) throws -> [String: Clip] {
        try readRows("SELECT id,data FROM vault WHERE id GLOB 'clip/*'", expected: expected) { id, bytes in
            guard var clip = try? PropertyListDecoder().decode(Clip.self, from: bytes),
                id == "clip/" + clip.id.uuidString
            else { return nil }
            clip.prepareSearch()
            return (id, clip)
        }
    }

    private struct Loaded<ID: Hashable & Sendable, Item: Sendable>: Sendable {
        var items: [ID: Item]
        var failed = false
    }

    // One range scan avoids a separate prepare and disk read transaction for
    // every item. The connection stays on its owner queue. Only the CPU work
    // on independent batches is parallel. A large record runs alone.
    private func readRows<ID: Hashable & Sendable, Item: Sendable>(
        _ query: String, expected: Int, decode: @escaping @Sendable (String, Data) -> (ID, Item)?
    ) throws -> [ID: Item] {
        let secret = key
        let output = OSAllocatedUnfairLock(
            initialState: Loaded<ID, Item>(items: .init(minimumCapacity: min(expected, 8192))))
        let jobs = DispatchGroup()
        let slots = DispatchSemaphore(value: min(4, max(1, ProcessInfo.processInfo.activeProcessorCount)))
        let limit = min(128, max(16, (expected + 3) / 4))
        let maxBytes = mebibyte / 2
        var batch = [(String, Data)]()
        var size = 0
        @Sendable func append(_ rows: [(String, Data)]) {
            let values = rows.map { row -> (ID, Item)? in
                guard let bytes = try? Vault.open(row.1, at: row.0, with: secret) else { return nil }
                return decode(row.0, bytes)
            }
            output.withLock { state in
                for value in values {
                    guard let value, state.items.updateValue(value.1, forKey: value.0) == nil else {
                        state.failed = true
                        return
                    }
                }
            }
        }
        func flush() throws {
            guard !batch.isEmpty else { return }
            guard !output.withLock({ $0.failed }) else { throw Issue.read }
            if expected < 48 || size > maxBytes {
                jobs.wait()
                append(batch)
            } else {
                slots.wait()
                DispatchQueue.global(qos: .userInitiated).async(group: jobs) { [batch] in
                    defer { slots.signal() }
                    append(batch)
                }
            }
            batch = []
            size = 0
        }
        try withStatement(query) { stmt in
            defer { jobs.wait() }
            var count = 0
            while true {
                switch sqlite3_step(stmt) {
                case SQLITE_DONE:
                    guard count == expected else { throw Issue.read }
                    return try flush()
                case SQLITE_ROW:
                    count += 1
                    let length = Int(sqlite3_column_bytes(stmt, 1))
                    guard count <= expected, length > 0, length <= Self.maximumRecordBytes,
                        let name = sqlite3_column_text(stmt, 0), let bytes = sqlite3_column_blob(stmt, 1)
                    else { throw Issue.read }
                    let id = String(cString: name)
                    guard id.utf8.count == sqlite3_column_bytes(stmt, 0) else { throw Issue.read }
                    if batch.count == limit || size + length > maxBytes { try flush() }
                    batch.append((id, Data(bytes: bytes, count: length)))
                    size += length
                    if size > maxBytes { try flush() }
                default: throw Issue.storage
                }
            }
        }
        return try output.withLock { state in
            guard !state.failed else { throw Issue.read }
            return state.items
        }
    }

    func remove(_ id: String) throws {
        try withStatement("DELETE FROM \(table(for: id)) WHERE id=?", id: id) { stmt in
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw Issue.storage }
        }
    }
    func removeCopy(_ id: UUID) throws {
        let suffix = id.uuidString
        try withStatement("DELETE FROM vault WHERE id=?") { stmt in
            for prefix in ["body/", "ocr/", "clip/"] {
                guard sqlite3_bind_text(stmt, 1, prefix + suffix, -1, transient) == SQLITE_OK,
                    sqlite3_step(stmt) == SQLITE_DONE, sqlite3_reset(stmt) == SQLITE_OK
                else { throw Issue.storage }
            }
        }
    }

    func clearHistory() throws {
        try exec("DELETE FROM vault WHERE id GLOB 'clip/*' OR id GLOB 'body/*' OR id GLOB 'ocr/*'")
    }
}

struct DeletedClip: Sendable {
    let id: UUID
    let metadata: Data
    let body: Data
    let ocr: Data?

    // Follow successful global changes during the ten-second undo window.
    // Only the owner of the encrypted snapshot keeps these changes alive.
    fileprivate final class Updates: Sendable {
        enum Edit: Sendable {
            case clearMedia
            case mark(MarkKind, String, String?)
            case file(URL, URL)
        }
        let edits = OSAllocatedUnfairLock(initialState: [Edit]())
        func append(_ edit: Edit) { edits.withLock { $0.append(edit) } }
    }
    fileprivate let updates = Updates()
}

extension Clip {
    mutating func clearMedia() {
        thumbnail = nil
        recognized = nil
        ocrBytes = nil
        imageRevision = nil
        scannedImages = nil
    }
}

final class Library {
    private let home: Vault
    private var vault: Vault
    var memoryOnly: Bool { vault !== home }
    // Only a successful retention pass certifies the current ordering, privacy
    // policy and byte total. Any other edit invalidates that certificate.
    private var retained: (sort: Position, protect: Bool, bytes: Int)?
    // Built on demand. A digest can occur more than once after switching
    // from "keep". Counts let us evict one copy without hiding the others.
    private var digestCounts: [Data: Int]?
    private(set) var records: [Clip] = [] {
        didSet {
            retained = nil
            digestCounts = nil
        }
    }
    private(set) var savedFilters = [SavedFilter]()
    private weak var undoUpdates: DeletedClip.Updates?
    private var snippets: SnippetStore
    private var launchConfirmed = false
    private var serial: Int64 = 0
    private(set) var unreadable = 0
    private(set) var unreadableFolders = false
    var recovering: Bool { vault.readOnly }
    var didEnterRecovery: (@Sendable ([Clip], Int) -> Void)?

    init(_ vault: Vault, memoryOnly: Bool = false) throws {
        home = vault
        self.vault = memoryOnly ? try Vault(key: SymmetricKey(size: .bits256)) : vault
        snippets = SnippetStore(vault)
        let keys = try vault.keys()
        let available = Set(keys)
        if !memoryOnly { try loadHistory(keys, available: available) }
        do { try snippets.load(keys: available) } catch Issue.read { unreadableFolders = true }
        if unreadable > 0 || unreadableFolders { try enterRecovery() }
    }

    /// The caller drains pending writes and invalidates their UI completions.
    /// No history record, reference or undo data is copied across the boundary.
    func switchHistory(memory: Bool) throws {
        guard memory != memoryOnly else { return }
        guard !recovering else { throw Issue.recovery }
        if memory {
            let temporary = try Vault(key: SymmetricKey(size: .bits256))
            vault = temporary
            records = []
            savedFilters = []
            serial = 0
        } else {
            let disk = try Library(home)
            vault = home
            records = disk.records
            savedFilters = disk.savedFilters
            serial = disk.serial
            unreadable = disk.unreadable
            unreadableFolders = disk.unreadableFolders
        }
        undoUpdates = nil
    }

    private func loadHistory(_ keys: [String], available: Set<String>) throws {
        if available.contains("filters") {
            do {
                let saved = try vault.get("filters", as: [SavedFilter].self) ?? []
                try SavedFilter.validate(saved)
                savedFilters = saved
            } catch Issue.storage { throw Issue.storage } catch { unreadable += 1 }
        }
        let ids = keys.filter { $0.hasPrefix("clip/") }
        var index: [String: Clip]?
        if !ids.isEmpty {
            // Recover individual readable rows on damaged input. A failed
            // SQLite operation must still abort the open rather than hide data.
            do { index = try vault.readClipIndex(expected: ids.count) } catch Issue.read { index = nil }
        }
        records.reserveCapacity(ids.count)
        for id in ids {
            do {
                let value: Clip?
                if let index { value = index[id] } else { value = try vault.get(id, as: Clip.self) }
                guard var clip = value, id == "clip/" + clip.id.uuidString,
                    available.contains("body/" + clip.id.uuidString), clip.created < Int64.max,
                    clip.lastUse < Int64.max,
                    clip.ocrBytes.map({
                        (1...Vault.maximumRecordBytes).contains($0) && available.contains("ocr/" + clip.id.uuidString)
                    }) ?? true,
                    (0...Vault.maximumRecordBytes).contains(clip.size)
                else { throw Issue.read }
                serial = max(serial, clip.created, clip.lastUse)
                if index == nil { clip.prepareSearch() }
                records.append(clip)
            } catch Issue.read { unreadable += 1 }
        }
        unreadable += keys.filter { $0.hasPrefix("body/") && !available.contains("clip/" + $0.dropFirst(5)) }.count
    }

    private func verifyContents(_ clip: Clip) throws {
        guard let payload = try vault.get("body/" + clip.id.uuidString, as: Payload.self),
            payload.validSources, payload.fingerprint == clip.digest
        else { throw Issue.read }
        if clip.ocrBytes != nil {
            guard let text = try vault.get("ocr/" + clip.id.uuidString, as: [String].self), text.count == 1
            else { throw Issue.read }
        }
    }

    private func enterRecovery() throws {
        guard !recovering else { return }
        try vault.protectOriginal()
        var readable = [Clip]()
        for clip in records {
            do {
                try autoreleasepool { try verifyContents(clip) }
                readable.append(clip)
            } catch Issue.read { unreadable += 1 }
        }
        records = readable
        didEnterRecovery?(records, unreadable)
    }
    // Keep the relative order of equal ranks. Sorting the much smaller list
    // of positions avoids repeatedly moving titles, indexes and thumbnails.
    private static func arrange(_ rows: inout [Clip], by sort: Position) {
        guard rows.count > 1 else { return }
        let created = sort == .created
        if rows.count < 24 {
            rows.sort { created ? $0.created > $1.created : $0.lastUse > $1.lastUse }
            return
        }
        var order = rows.indices.map { (offset: $0, rank: created ? rows[$0].created : rows[$0].lastUse) }
        guard order.indices.dropFirst().contains(where: { order[$0 - 1].rank < order[$0].rank }) else { return }
        order.sort { $0.rank > $1.rank }
        rows = order.map { rows[$0.offset] }
    }

    private func persist(
        _ clip: Clip, body: Data?, ocr: Data?, removeOCR: Bool
    ) throws {
        let key = clip.id.uuidString
        if let body { try vault.write(body, at: "body/" + key) }
        if let ocr {
            try vault.write(ocr, at: "ocr/" + key)
        } else if removeOCR {
            try vault.remove("ocr/" + key)
        }
        try vault.put(clip, at: "clip/" + key)
    }

    // Only take this path with a valid retention certificate. No row can
    // be evicted if the full set still fits and the protection policy is
    // unchanged. A touch either preserves order or creates the newest rank.
    private func replaceIfRetained(
        _ clip: Clip, prefs: Preferences, body: Data?, ocr: Data?
    ) throws -> Bool {
        guard let last = retained, last.sort == prefs.sort, last.protect == prefs.protect,
            records.count <= prefs.maxItems, !clip.hidden, let first = records.first,
            let i = records.firstIndex(where: { $0.id == clip.id })
        else { return false }
        let prior = records[i]
        guard !prior.hidden, prior.digest == clip.digest, prior.created == clip.created else { return false }
        let move = prefs.sort == .used && clip.lastUse != prior.lastUse
        guard !move || clip.lastUse > first.lastUse else { return false }
        let bytes = last.bytes - prior.footprint + clip.footprint
        guard bytes <= prefs.maxSize * mebibyte else { return false }
        try vault.transaction {
            try persist(clip, body: body, ocr: ocr, removeOCR: prior.ocrBytes != nil && clip.ocrBytes == nil)
        }
        // A failed COMMIT must leave both the old copy and the indexes intact.
        let counts = digestCounts
        if move && i != 0 {
            records.remove(at: i)
            records.insert(clip, at: 0)
        } else {
            records[i] = clip
        }
        digestCounts = counts
        retained = (prefs.sort, prefs.protect, bytes)
        return true
    }

    func sortOnly(_ sort: Position) {
        Self.arrange(&records, by: sort)
    }
    func exportReadable(to url: URL) throws {
        guard !memoryOnly else { throw Issue.privacy }
        try vault.exportVerified(records, folders: folders(), filters: savedFilters, to: url)
    }
    func folders() throws -> [Folder] {
        if unreadableFolders { return [] }
        return try snippets.read()
    }
    func takeInitialFolders() throws -> [Folder] { snippets.current }
    func confirmLaunch() throws {
        guard !recovering, !unreadableFolders else { throw Issue.recovery }
        try snippets.activate()
        launchConfirmed = true
    }

    // Only on the store queue after handover. The normal open keeps lazy
    // loading. Authenticate bodies one by one only for the one-time rebuild.
    func optimizeHistory(beforeCommit: () throws -> Void = {}) throws {
        guard launchConfirmed, !memoryOnly, !recovering, !unreadableFolders else { return }
        do {
            try vault.repack(
                verify: {
                    for clip in records { try autoreleasepool { try verifyContents(clip) } }
                }, beforeCommit: beforeCommit)
        } catch Issue.read {
            try enterRecovery()
            throw Issue.read
        }
    }
    func saveFolders(_ folders: [Folder], edit: SnippetStore.Edit? = nil) throws {
        guard !recovering, !unreadableFolders else { throw Issue.recovery }
        try home.transaction { try snippets.write(folders, edit: edit) }
        snippets.committed(folders)
    }
    func payload(_ id: UUID) throws -> Payload {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw Issue.missing }
        return try payload(at: index)
    }
    // A batch resolves all positions once on the same serial queue. Never retain a position across writes.
    func payload(at index: Int) throws -> Payload {
        guard records.indices.contains(index) else { throw Issue.missing }
        let row = records[index]
        do {
            guard let value = try vault.get("body/" + row.id.uuidString, as: Payload.self),
                value.validSources, value.fingerprint == row.digest
            else { throw Issue.read }
            return value
        } catch Issue.read {
            // Metadata can be intact even when reading an encrypted body later fails.
            try enterRecovery()
            throw Issue.read
        }
    }
    private func next() -> Int64 {
        serial += 1
        return serial
    }

    private func previousCopy(_ digest: Data) -> Clip? {
        if digestCounts == nil {
            var counts = [Data: Int](minimumCapacity: records.count)
            for record in records { counts[record.digest, default: 0] += 1 }
            digestCounts = counts
        }
        guard let count = digestCounts?[digest] else { return nil }
        if count == 1 || retained?.sort == .used { return records.first { $0.digest == digest } }
        return records.lazy.filter { $0.digest == digest }.max { $0.lastUse < $1.lastUse }
    }

    @discardableResult
    func insert(
        _ body: Payload, prefs: Preferences, date: Date = Date(), thumbnail: Data? = nil, revision: Data? = nil,
        scannedImages: Int? = nil
    ) throws -> UUID? {
        let byteCount = body.byteCount
        guard !body.items.isEmpty, !body.items.contains(where: \.isEmpty), byteCount > 0 else { return nil }
        guard body.validSources else { throw Issue.format }
        guard !body.concealed || !prefs.protect, !body.remote || !prefs.excludeRemote, !body.isExcluded(by: prefs)
        else { return nil }
        guard byteCount <= prefs.itemSize * mebibyte else {
            throw Issue.size(byteCount, prefs.itemSize * mebibyte)
        }
        let digest = body.fingerprint
        let previous = prefs.duplicates == .keep ? nil : previousCopy(digest)
        if previous != nil && prefs.duplicates == .ignore { return nil }
        if launchConfirmed { try vault.prepareForHistoryWrite() }
        let order = next()
        let kind = body.kind
        var clip =
            previous
            ?? Clip(
                created: order, lastUse: order, date: date, digest: digest, size: 0, title: "", kind: kind,
                hidden: body.concealed, source: body.source)
        clip.lastUse = order
        clip.copiedAt = date
        if previous != nil { clip.copyID = UUID() }
        clip.source = body.source
        clip.kind = kind
        clip.indexPayload(body)
        if clip.imageRevision != revision || (kind == .files && revision == nil) {
            clip.clearMedia()
        }
        clip.imageRevision = revision
        if let scannedImages {
            clip.scannedImages = scannedImages
        } else if clip.recognized == nil {
            clip.scannedImages = nil
        }
        if let thumbnail, !body.concealed, prefs.thumbnails { clip.thumbnail = thumbnail }
        clip.prepareSearch()
        // The digest omits the source and sorts flavors. Only reuse a verified, identical body.
        // Keep the extra decode bounded, even when the per-item limit is much higher.
        if let prior = previous, prior.source == body.source, (mebibyte...32 * mebibyte).contains(byteCount),
            try payload(prior.id).matchesStoredBody(body)
        {
            try commit(clip, prefs: prefs)
        } else {
            let key = "body/" + clip.id.uuidString
            let encrypted = try vault.seal(body, id: key)
            clip.size = encrypted.count
            try commit(clip, prefs: prefs, body: encrypted, inserting: previous == nil)
            if byteCount >= 4 * mebibyte { vault.trimLargeJournal() }
        }
        return clip.id
    }

    func touch(_ id: UUID, prefs: Preferences) throws {
        guard var clip = records.first(where: { $0.id == id }) else { throw Issue.missing }
        clip.lastUse = next()
        try commit(clip, prefs: prefs)
    }
    func setPinned(_ pinned: Bool, captureID: UUID, prefs: Preferences) throws {
        guard var clip = records.first(where: { $0.captureID == captureID }) else { throw Issue.changed }
        guard !clip.hidden, !pinned || !clip.isExcluded(by: prefs) else { throw Issue.privacy }
        guard pinned != clip.isPinned else { return }
        clip.pinnedAt = pinned ? Date() : nil
        try commit(clip, prefs: prefs)
    }
    func fullRecognition(_ clip: Clip) throws -> String? {
        guard clip.ocrBytes != nil else { return clip.recognized }
        do {
            guard let text = try vault.get("ocr/" + clip.id.uuidString, as: [String].self), text.count == 1 else {
                throw Issue.read
            }
            return text[0]
        } catch Issue.read {
            try enterRecovery()
            throw Issue.read
        }
    }

    private func storeRecognition(_ value: String, clip: inout Clip) throws -> Data? {
        let start = value.shortened(10000)
        clip.recognized = start
        clip.ocrBytes = nil
        guard start.utf8.count < value.utf8.count else { return nil }
        let encrypted = try vault.seal([value], id: "ocr/" + clip.id.uuidString)
        clip.ocrBytes = encrypted.count
        return encrypted
    }

    func recognize(_ id: UUID, text: String, prefs: Preferences, revision: Data? = nil) throws {
        guard var clip = records.first(where: { $0.id == id }), !clip.hidden, clip.recognized == nil,
            clip.imageRevision == revision
        else { return }
        let ocr = try storeRecognition(text, clip: &clip)
        clip.prepareSearch()
        try commit(clip, prefs: prefs, ocr: ocr)
    }

    func attachMedia(
        to capture: UUID, expected: Data?, input: Media.Input, result: Media.Output, prefs: Preferences
    ) throws {
        guard var clip = records.first(where: { $0.captureID == capture }),
            clip.imageRevision == expected, clip.canGroup(prefs), input.isCurrent, prefs.enabled.contains(.image)
        else { return }
        if input.revision != expected { clip.clearMedia() }
        var tail: Data?
        if prefs.ocr, let text = result.text {
            tail = try storeRecognition(text, clip: &clip)
            clip.scannedImages = result.scanned
        }
        if prefs.thumbnails, let image = result.thumbnail { clip.thumbnail = image }
        guard result.thumbnail != nil || result.text != nil else { return }
        clip.imageRevision = input.revision
        clip.prepareSearch()
        try commit(clip, prefs: prefs, ocr: tail)
    }

    func clearDerived() throws {
        var next = records
        try vault.transaction {
            for i in next.indices
            where next[i].recognized != nil || next[i].thumbnail != nil || next[i].imageRevision != nil
                || next[i].scannedImages != nil
            {
                if next[i].ocrBytes != nil { try vault.remove("ocr/" + next[i].id.uuidString) }
                next[i].clearMedia()
                next[i].prepareSearch()
                try vault.put(next[i], at: "clip/" + next[i].id.uuidString)
            }
        }
        records = next
        undoUpdates?.append(.clearMedia)
    }
    func apply(_ prefs: Preferences) throws {
        try commit(nil, prefs: prefs)
    }
    func removeForUndo(_ id: UUID, captureID: UUID, requireUndo: Bool = false) throws -> DeletedClip? {
        guard let item = records.first(where: { $0.id == id }), item.captureID == captureID else { throw Issue.changed }
        guard !requireUndo || item.canVerifyPaste else { throw Issue.changed }
        var undo: DeletedClip?
        if item.supportsUndo {
            undo = try DeletedClip(
                id: id, metadata: vault.seal(item, id: "clip/" + id.uuidString),
                body: vault.seal(payload(id), id: "body/" + id.uuidString),
                ocr: item.ocrBytes == nil
                    ? nil : vault.seal([try fullRecognition(item) ?? ""], id: "ocr/" + id.uuidString))
        }
        try delete(id)
        undoUpdates = undo?.updates
        return undo
    }
    func restore(_ item: DeletedClip, prefs: Preferences) throws {
        guard undoUpdates === item.updates else { throw Issue.changed }
        var clip = try vault.unseal(item.metadata, at: "clip/" + item.id.uuidString, as: Clip.self)
        var body = item.body
        for edit in item.updates.edits.withLock({ $0 }) {
            switch edit {
            case .clearMedia: clip.clearMedia()
            case .mark(let kind, let old, let new):
                try clip.setMarks(Names.replacing(old, by: new, in: clip.marks(kind)), kind: kind)
            case .file(let from, let to):
                guard clip.kind == .files || clip.formats?.contains(.files) == true else { continue }
                var value = try vault.unseal(body, at: "body/" + item.id.uuidString, as: Payload.self)
                if value.renameReferences(from: from, to: to) {
                    body = try renamed(&clip, body: value, prefs: prefs)
                }
            }
        }
        guard !clip.hidden, !clip.isExcluded(by: prefs), !records.contains(where: { $0.id == clip.id }),
            records.count < prefs.maxItems,
            records.reduce(clip.footprint, { $0 + $1.footprint }) <= prefs.maxSize * mebibyte
        else { throw Issue.changed }
        clip.prepareSearch()
        try commit(clip, prefs: prefs, body: body, ocr: clip.ocrBytes != nil ? item.ocr : nil)
        undoUpdates = nil
    }

    func delete(_ id: UUID) throws {
        try vault.transaction { try vault.removeCopy(id) }
        records.removeAll { $0.id == id }
    }
    func deleteCopies(_ captures: Set<UUID>, includingPinned: Bool = false) throws {
        // A scheduled retry may refer to a copy pinned after the failed transaction.
        let ids = Set(records.filter { (includingPinned || !$0.isPinned) && captures.contains($0.captureID) }.map(\.id))
        guard !ids.isEmpty else { return }
        if ids.count == records.count { return try clear() }
        try vault.transaction { for id in ids { try vault.removeCopy(id) } }
        records.removeAll { ids.contains($0.id) }
    }
    var unpinnedCaptures: Set<UUID> { Set(records.lazy.filter { !$0.isPinned }.map(\.captureID)) }
    func clear() throws {
        try vault.transaction { try vault.clearHistory() }
        records = []
        undoUpdates = nil
    }
    private func commit(
        _ updated: Clip?, prefs: Preferences, body: Data? = nil, ocr: Data? = nil, inserting: Bool = false
    ) throws {
        // A fresh capture ranks first under both orders. At capacity, only
        // an unpinned last row can be evicted without reapplying the policy.
        if inserting, let clip = updated, let body, let last = retained, last.sort == prefs.sort,
            last.protect == prefs.protect, prefs.maxItems > 0, records.count <= prefs.maxItems
        {
            let tail = records.count == prefs.maxItems ? records.last : nil
            let bytes = last.bytes + clip.footprint - (tail?.footprint ?? 0)
            if tail?.isPinned != true, bytes <= prefs.maxSize * mebibyte {
                let key = clip.id.uuidString
                let metadata = try vault.seal(clip, id: "clip/" + key)
                try vault.transaction {
                    try vault.write(body, at: "body/" + key)
                    try vault.write(metadata, at: "clip/" + key)
                    if let tail { try vault.removeCopy(tail.id) }
                }
                var counts = digestCounts
                if tail != nil { records.removeLast() }
                records.insert(clip, at: 0)
                if let digest = tail?.digest, let n = counts?[digest] {
                    counts?[digest] = n == 1 ? nil : n - 1
                }
                counts?[clip.digest, default: 0] += 1
                digestCounts = counts
                retained = (prefs.sort, prefs.protect, bytes)
                return
            }
        }
        if !inserting, let updated, try replaceIfRetained(updated, prefs: prefs, body: body, ocr: ocr) { return }
        var next = records
        var removeOCR = false
        if let updated {
            if !inserting, let idx = next.firstIndex(where: { $0.id == updated.id }) {
                removeOCR = next[idx].ocrBytes != nil && updated.ocrBytes == nil
                next[idx] = updated
            } else {
                next.append(updated)
            }
        }
        Self.arrange(&next, by: prefs.sort)
        // Reserve count and bytes before trimming, without reordering the macro history.
        var slots = prefs.maxItems
        var available = prefs.maxSize * mebibyte
        for clip in next where clip.isPinned {
            slots -= 1
            available -= clip.footprint
        }
        guard slots >= 0, available >= 0 else { throw Issue.pinnedLimit }
        let hasPins = slots < prefs.maxItems
        var removed = [UUID]()
        // Compact this transaction's sorted copy in place. Keep the original
        // array intact until every affected row has been committed.
        var kept = 0
        for i in next.indices {
            if !next[i].isPinned {
                let bytes = next[i].footprint
                if slots == 0 || bytes > available || (prefs.protect && next[i].hidden) {
                    removed.append(next[i].id)
                    continue
                }
                slots -= 1
                available -= bytes
            }
            if kept != i { next[kept] = next[i] }
            kept += 1
        }
        next.removeLast(next.count - kept)
        if let updated, removed.contains(updated.id) {
            if hasPins && updated.footprint <= prefs.maxSize * mebibyte { throw Issue.pinnedLimit }
            throw Issue.size(updated.footprint, prefs.maxSize * mebibyte)
        }
        if updated != nil || !removed.isEmpty {
            try vault.transaction {
                if let clip = updated {
                    try persist(clip, body: body, ocr: ocr, removeOCR: removeOCR)
                }
                for id in removed { try vault.removeCopy(id) }
            }
        }
        records = next
        retained = (prefs.sort, prefs.protect, prefs.maxSize * mebibyte - available)
    }
}

extension Clip {
    var footprint: Int {
        // Revisited for every retained row on each write. Count in place.
        var units = title.utf16.count
        if let recognized { units += recognized.utf16.count }
        if let indexedText { units += indexedText.utf16.count }
        if let address { units += address.utf16.count }
        if let source { units += source.utf16.count }
        if let additionalSources { for source in additionalSources { units += source.utf16.count } }
        return size + (thumbnail?.count ?? 0) + (ocrBytes ?? 0) + units * 2 + markBytes + 1024
    }
}

extension Library {
    /// Append older items in a single transaction. Existing Clips data always keeps its place.
    func importClipy(
        from file: URL, includingHistory: Bool, existing: [Folder], prefs: Preferences
    ) throws -> ClipyTransfer {
        guard !memoryOnly || !includingHistory else { throw Issue.privacy }
        let reader = try ClipyReader(file)
        var merged = existing
        var matched = Set<UUID>()
        for folder in try reader.folders() {
            if let same = existing.first(where: {
                $0.parentID == nil && !matched.contains($0.id) && $0.equivalent(to: folder)
            }) {
                matched.insert(same.id)
            } else {
                merged.append(folder)
            }
        }
        let total = includingHistory ? try reader.historyCount() : 0
        var seen = Set(records.map(\.digest))
        var bytes = records.reduce(0) { $0 + $1.footprint }
        var appended = [Clip]()
        let firstCreated = records.map(\.created).min() ?? 1
        let firstUsed = records.map(\.lastUse).min() ?? 1
        guard firstCreated > Int64.min + 1000, firstUsed > Int64.min + 1000 else { throw Issue.read }
        var created = [Int64]()
        var used = [Int64]()
        let maximum = prefs.maxSize * mebibyte
        try home.transaction {
            try snippets.write(merged)
            if total > 0 {
                try reader.forEachHistory(
                    prefs: prefs, capacity: { self.records.count + appended.count < prefs.maxItems && bytes < maximum }
                ) { body, date, creation, use, ocr in
                    let digest = body.fingerprint
                    guard !seen.contains(digest), bytes + body.byteCount <= maximum else { return }
                    var clip = Clip(
                        created: 0, lastUse: 0, date: date, digest: digest, size: 0, title: "",
                        kind: body.kind, hidden: false, source: nil, recognized: ocr)
                    let key = "body/" + clip.id.uuidString
                    let sealed = try self.vault.seal(body, id: key)
                    clip.size = sealed.count
                    // Imported file URLs remain references. Never dereference a path from another database.
                    clip.indexPayload(body)
                    if body.kind == .image, prefs.thumbnails,
                        let image = Media.image(Payload(body.items, remote: true), prefs: prefs)
                    {
                        clip.thumbnail = Media.preview(image)
                    }
                    guard bytes + clip.footprint <= maximum else { return }
                    try self.vault.write(sealed, at: key)
                    created.append(creation)
                    used.append(use)
                    clip.prepareSearch()
                    appended.append(clip)
                    bytes += clip.footprint
                    seen.insert(digest)
                }
            }
            // The import order breaks timestamp ties deterministically. All ranks are below existing items.
            for (offset, index) in created.indices.sorted(by: { created[$0] > created[$1] }).enumerated() {
                appended[index].created = firstCreated - Int64(offset + 1)
            }
            for (offset, index) in used.indices.sorted(by: { used[$0] > used[$1] }).enumerated() {
                appended[index].lastUse = firstUsed - Int64(offset + 1)
            }
            for clip in appended { try vault.put(clip, at: "clip/" + clip.id.uuidString) }
            try reader.verifySnapshot()
        }
        snippets.committed(merged)
        records.append(contentsOf: appended)
        return ClipyTransfer(
            folders: merged, folderCount: merged.count - existing.count, historyCount: appended.count,
            skipped: total - appended.count)
    }
}

extension Library {
    func organize(_ change: OrganizationChange, prefs: Preferences) throws {
        var changed = [Int: Clip]()
        var updatedMark: DeletedClip.Updates.Edit?
        var filters = savedFilters
        switch change {
        case .toggle(let id, let kind, let name):
            guard let i = records.firstIndex(where: { $0.captureID == id && $0.canGroup(prefs) }) else {
                throw Issue.changed
            }
            var clip = records[i]
            var marks = clip.marks(kind)
            let value = try Names.checked(name)
            if marks.contains(value) { marks.removeAll { $0 == value } } else { marks.append(value) }
            try clip.setMarks(marks, kind: kind)
            changed[i] = clip
        case .rename(let kind, let old, let new):
            let target = try new.map(Names.checked)
            updatedMark = .mark(kind, old, target)
            for i in records.indices where records[i].marks(kind).contains(old) {
                var clip = records[i]
                try clip.setMarks(Names.replacing(old, by: target, in: clip.marks(kind)), kind: kind)
                changed[i] = clip
            }
            for i in filters.indices where filters[i].criteria[kind] == old { filters[i].criteria[kind] = target }
        case .save(let value):
            if let i = filters.firstIndex(where: { $0.id == value.id }) {
                filters[i] = value
            } else {
                filters.append(value)
            }
        case .remove(let id): filters.removeAll { $0.id == id }
        }
        try SavedFilter.validate(filters)
        // Adding a mark must never evict another record to make room.
        if !changed.isEmpty {
            let footprint = records.indices.reduce(0) { $0 + (changed[$1] ?? records[$1]).footprint }
            guard footprint <= prefs.maxSize * mebibyte else { throw Issue.tooLarge }
        }
        try vault.transaction {
            for clip in changed.values { try vault.put(clip, at: "clip/" + clip.id.uuidString) }
            if filters != savedFilters { try vault.put(filters, at: "filters") }
        }
        for (i, clip) in changed { records[i] = clip }
        if let updatedMark { undoUpdates?.append(updatedMark) }
        savedFilters = filters
    }
}

extension Library {
    private static let staging = "portable/presentation"
    /// Staged in the very same SQLite transaction as the restored contents.
    /// A crash before UserDefaults is flushed merely replays idempotent UI settings.
    func pendingPresentation() throws -> PortableSettings? {
        try home.get(Self.staging, as: PortableSettings.self)
    }
    func acknowledgePresentation() throws { try home.remove(Self.staging) }

    func archive(parts: Set<ArchivePart>, prefs: Preferences, folders: [Folder]) throws -> PortableArchive {
        guard !recovering, !parts.isEmpty else { throw Issue.recovery }
        if memoryOnly && !parts.isSubset(of: [.settings, .snippets]) { throw Issue.privacy }
        var result = PortableArchive(parts: parts)
        if parts.contains(.settings) { result.settings = PortableSettings(prefs) }
        if parts.contains(.snippets) { result.folders = folders }
        if parts.contains(.filters) { result.filters = savedFilters }
        guard !parts.isDisjoint(with: [.tags, .collections, .pins, .history]) else { return result }
        var bytes = 0
        for (index, clip) in records.enumerated() where clip.canGroup(prefs) {
            let include = parts.contains(clip.isPinned ? .pins : .history)
            let tags = parts.contains(.tags) ? clip.tags : nil
            let collections = parts.contains(.collections) ? clip.collections : nil
            if !include && tags == nil && collections == nil { continue }
            // Only board bytes are examined. A file representation never causes
            // the referenced path to be read, resolved or embedded.
            let original = try payload(at: index)
            guard !original.concealed, !original.remote, !original.isExcluded(by: prefs) else { continue }
            let body = original.portable
            if include { bytes += body.byteCount }
            guard bytes <= 128 * mebibyte else { throw Issue.tooLarge }
            result.items.append(
                ArchiveItem(
                    digest: body.fingerprint, body: include ? body : nil,
                    date: include ? (clip.copiedAt ?? clip.date) : nil, pin: include ? clip.pinnedAt : nil,
                    tags: tags, collections: collections))
        }
        return result
    }

    private func portableFileDigests(_ prefs: Preferences) throws -> [UUID: Data] {
        var result = [UUID: Data]()
        for (i, clip) in records.enumerated()
        where clip.canGroup(prefs) && (clip.kind == .files || clip.formats?.contains(.files) == true) {
            result[clip.id] = try payload(at: i).portable.fingerprint
        }
        return result
    }

    func inspectArchive(
        _ archive: PortableArchive, existing: [Folder], prefs: Preferences
    ) throws -> PortableArchive.Stats {
        let files = archive.items.isEmpty ? [:] : try portableFileDigests(prefs)
        let local = records.lazy.filter { $0.canGroup(prefs) }.map { files[$0.id] ?? $0.digest }
        return archive.inspect(digests: Set(local), existing: existing, saved: savedFilters, prefs: prefs)
    }

    /// Build all changes against local copies. Neither privacy settings nor
    /// history limits are imported. A capacity failure rolls back every section.
    func restoreArchive(
        _ archive: PortableArchive, choice: ArchiveChoice, current: Preferences, existing: [Folder]
    ) throws -> ArchiveResult {
        guard !recovering, !choice.parts.isEmpty, choice.parts.isSubset(of: archive.parts) else { throw Issue.format }
        guard !memoryOnly || choice.parts.isSubset(of: [.settings, .snippets]) else { throw Issue.privacy }
        try archive.validate()
        let parts = choice.parts
        let replacing = choice.replace
        var next = current
        if let options = archive.settings, parts.contains(.settings) {
            next = options.apply(to: current, replace: replacing, trusted: choice.trusted)
        }

        var groups = existing
        if var incoming = archive.folders, parts.contains(.snippets) {
            if !choice.trusted {
                for i in incoming.indices {
                    incoming[i].shortcut = nil
                    for j in incoming[i].snippets.indices {
                        incoming[i].snippets[j].macros = false
                        incoming[i].snippets[j].shortcut = nil
                    }
                }
            }
            let merge = FolderMerge(existing: replacing ? [] : existing, incoming: incoming, shortcuts: next.shortcuts)
            try merge.validate()
            groups = merge.folders
        }
        var searches = savedFilters
        if let saved = archive.filters, parts.contains(.filters) {
            if replacing { searches = [] }
            for var filter in saved {
                if searches.contains(where: {
                    $0.name.lowercased() == filter.name.lowercased() && $0.criteria == filter.criteria
                        && $0.query == filter.query
                }) {
                    continue
                }
                if searches.contains(where: { $0.id == filter.id }) { filter.id = UUID() }
                var suffix = 2
                let base = filter.name
                while searches.contains(where: { $0.name.lowercased() == filter.name.lowercased() }) {
                    filter.name = base.shortened(55) + " (\(suffix))"
                    suffix += 1
                }
                searches.append(filter)
            }
            try SavedFilter.validate(searches)
        }
        let affectsRecords = !parts.isDisjoint(with: [.tags, .collections, .pins, .history])
        let files = affectsRecords && !archive.items.isEmpty ? try portableFileDigests(current) : [:]
        var projected = records
        var removed = [UUID]()
        var preserved = [Data: [Clip]]()
        var dirty = Set<UUID>()
        var rank = serial
        var added = 0
        var skipped = 0
        try home.transaction {
            if parts.contains(.snippets) { try snippets.write(groups) }
            if parts.contains(.settings) { try home.put(PortableSettings(next), at: Self.staging) }
            if parts.contains(.filters) { try vault.put(searches, at: "filters") }
            guard affectsRecords else { return }
            if replacing {
                projected.removeAll { clip in
                    guard clip.canGroup(current), parts.contains(clip.isPinned ? .pins : .history) else { return false }
                    removed.append(clip.id)
                    if clip.tags != nil || clip.collections != nil {
                        preserved[files[clip.id] ?? clip.digest, default: []].append(clip)
                    }
                    return true
                }
                for i in projected.indices where projected[i].canGroup(current) {
                    if parts.contains(.tags) && projected[i].tags != nil {
                        projected[i].tags = nil
                        dirty.insert(projected[i].id)
                    }
                    if parts.contains(.collections) && projected[i].collections != nil {
                        projected[i].collections = nil
                        dirty.insert(projected[i].id)
                    }
                }
            }
            var byDigest = [Data: Int]()
            for i in projected.indices where projected[i].canGroup(current) {
                let digest = files[projected[i].id] ?? projected[i].digest
                if byDigest[digest] == nil { byDigest[digest] = i }
            }
            for id in removed { try vault.removeCopy(id) }
            for item in archive.items.reversed() {
                let content = parts.contains(item.pin == nil ? .history : .pins)
                if prefsExclude(item, current) {
                    if replacing && content { throw Issue.privacy }
                    skipped += 1
                    continue
                }
                var position = byDigest[item.digest]
                if let body = item.body, content, position == nil {
                    guard body.byteCount <= next.itemSize * mebibyte, projected.count < next.maxItems,
                        rank < Int64.max - 1
                    else { throw Issue.xml(tr("archive.capacity")) }
                    rank += 1
                    var clip = Clip(
                        created: rank, lastUse: rank, date: item.date ?? Date(), digest: item.digest, size: 0,
                        title: "",
                        kind: body.kind, hidden: false, source: body.source)
                    clip.copiedAt = item.date
                    clip.indexPayload(body)
                    clip.prepareSearch()
                    let path = "body/" + clip.id.uuidString
                    let encrypted = try vault.seal(body, id: path)
                    clip.size = encrypted.count
                    try vault.write(encrypted, at: path)
                    position = projected.count
                    byDigest[item.digest] = position
                    projected.append(clip)
                    added += 1
                }
                guard let i = position else {
                    skipped += 1
                    continue
                }
                var clip = projected[i]
                if parts.contains(.pins), let pin = item.pin, !clip.isPinned { clip.pinnedAt = pin }
                for mark in MarkKind.allCases {
                    let included = parts.contains(mark == .tag ? .tags : .collections)
                    var existing = clip.marks(mark)
                    // Replacing history alone must not silently clear local
                    // labels from content that survived the replacement.
                    let names =
                        included
                        ? (mark == .tag ? item.tags : item.collections)
                        : preserved[item.digest]?.flatMap { $0.marks(mark) }
                    for name in names ?? [] where !existing.contains(name) { existing.append(name) }
                    try clip.setMarks(existing, kind: mark)
                }
                dirty.insert(clip.id)
                projected[i] = clip
            }
            guard projected.reduce(0, { $0 + $1.footprint }) <= next.maxSize * mebibyte else {
                throw Issue.xml(tr("archive.capacity"))
            }
            for clip in projected where dirty.contains(clip.id) {
                try vault.put(clip, at: "clip/" + clip.id.uuidString)
            }
        }
        if parts.contains(.snippets) { snippets.committed(groups) }
        savedFilters = searches
        records = projected
        sortOnly(next.sort)
        serial = rank
        return ArchiveResult(
            folders: groups, settings: next, records: records, filters: searches, added: added, skipped: skipped)
    }
    private func prefsExclude(_ item: ArchiveItem, _ prefs: Preferences) -> Bool {
        guard let body = item.body else { return false }
        return body.isExcluded(by: prefs)
            || body.items.joined().contains { flavor in
                guard let kind = BoardType(flavor.type).kind else { return true }
                return !prefs.enabled.contains(kind)
            }
    }
}

extension Library {
    private func renamed(_ clip: inout Clip, body: Payload, prefs: Preferences) throws -> Data {
        guard body.byteCount <= prefs.itemSize * mebibyte else { throw Issue.tooLarge }
        clip.digest = body.fingerprint
        clip.copyID = UUID()
        clip.indexPayload(body)
        // A file stamp includes ctime. Old tasks must not attach to this name.
        clip.imageRevision = nil
        clip.prepareSearch()
        let encrypted = try vault.seal(body, id: "body/" + clip.id.uuidString)
        clip.size = encrypted.count
        return encrypted
    }

    /// Stage new encrypted references first. Only move the file when every
    /// SQLite write has succeeded. Compensate a failing COMMIT without overwrite.
    func renameFile(
        _ request: RenameRequest, name: String, capture: UUID, index: Int, prefs: Preferences,
        beforeCommit: () throws -> Void = {}
    ) throws {
        guard !recovering, let row = records.first(where: { $0.captureID == capture && $0.canGroup(prefs) }),
            try payload(row.id).file(at: index).path == request.source.path
        else { throw Issue.changed }
        let destination = try request.destination(name)
        var next = records
        var moved = false
        do {
            try vault.transaction {
                for i in next.indices
                where !next[i].hidden && (next[i].kind == .files || next[i].formats?.contains(.files) == true) {
                    try autoreleasepool {
                        var body = try payload(at: i)
                        guard body.renameReferences(from: request.source, to: destination) else { return }
                        var clip = next[i]
                        let encrypted = try renamed(&clip, body: body, prefs: prefs)
                        try vault.write(encrypted, at: "body/" + clip.id.uuidString)
                        try vault.put(clip, at: "clip/" + clip.id.uuidString)
                        next[i] = clip
                    }
                }
                guard next.reduce(0, { $0 + $1.footprint }) <= prefs.maxSize * mebibyte else { throw Issue.tooLarge }
                try request.move(destination)
                moved = true
                try beforeCommit()
            }
        } catch {
            if moved {
                do { try request.move(destination, undo: true) } catch {
                    throw Issue.xml(tr("file.recovery", destination.lastPathComponent))
                }
            }
            throw error
        }
        records = next
        undoUpdates?.append(.file(request.source, destination))
    }
}
