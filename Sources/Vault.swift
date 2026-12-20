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
    private let location: URL?
    private(set) var readOnly = false
    private let encoder = PropertyListEncoder()
    private let decoder = PropertyListDecoder()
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
            guard try get("version", as: [Int].self) == [1] else { throw Issue.read }
        } else {
            try exec(
                "PRAGMA journal_mode=DELETE; PRAGMA auto_vacuum=FULL; CREATE TABLE vault(id TEXT PRIMARY KEY, data BLOB NOT NULL) WITHOUT ROWID;"
            )
            try put([1], at: "version")
        }
    }

    func protectOriginal() throws {
        try exec("PRAGMA query_only=ON")
        readOnly = true
    }
    func exportVerified(_ records: [Clip], folders: [Folder], to target: URL) throws {
        guard target.isFileURL, !FileManager.default.fileExists(atPath: target.path),
            location?.standardizedFileURL != target.standardizedFileURL
        else { throw Issue.storage }
        let stage = target.deletingLastPathComponent().appendingPathComponent(".Clips-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: stage) }
        let backup = try Vault(url: stage, key: key)
        try backup.transaction {
            try backup.put(folders, at: "folders")
            for item in records {
                let key = "body/" + item.id.uuidString
                guard let payload = try get(key, as: Payload.self), payload.fingerprint == item.digest else {
                    throw Issue.read
                }
                try backup.put(payload, at: key)
                try backup.put(item, at: "clip/" + item.id.uuidString)
            }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stage.path)
        try FileManager.default.moveItem(at: stage, to: target)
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
            guard status == SQLITE_ROW else { throw Issue.storage }
            let count = Int(sqlite3_column_bytes(stmt, 0))
            guard count > 0 && count <= Self.maximumRecordBytes, let bytes = sqlite3_column_blob(stmt, 0) else {
                throw Issue.read
            }
            do {
                let box = try AES.GCM.SealedBox(combined: Data(bytes: bytes, count: count))
                let clear = try AES.GCM.open(box, using: key, authenticating: Data(id.utf8))
                return try decoder.decode(type, from: clear)
            } catch { throw Issue.read }
        }
    }
    func unseal<T: Decodable>(_ data: Data, at id: String, as type: T.Type) throws -> T {
        let box = try AES.GCM.SealedBox(combined: data)
        return try decoder.decode(type, from: AES.GCM.open(box, using: key, authenticating: Data(id.utf8)))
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

struct DeletedClip: Sendable {
    let id: UUID
    let metadata: Data
    let body: Data
}

final class Library {
    private let vault: Vault
    private(set) var records: [Clip] = []
    private var initialFolders: [Folder]?
    private var serial: Int64 = 0
    private(set) var unreadable = 0
    private(set) var unreadableFolders = false
    var recovering: Bool { vault.readOnly }
    var didEnterRecovery: (@Sendable ([Clip], Int) -> Void)?

    init(_ vault: Vault) throws {
        self.vault = vault
        let keys = try vault.keys()
        let available = Set(keys)
        for id in keys where id.hasPrefix("clip/") {
            do {
                guard let clip = try vault.get(id, as: Clip.self), id == "clip/" + clip.id.uuidString,
                    available.contains("body/" + clip.id.uuidString), clip.created < Int64.max,
                    clip.lastUse < Int64.max,
                    (0...Vault.maximumRecordBytes).contains(clip.size)
                else { throw Issue.read }
                serial = max(serial, clip.created, clip.lastUse)
                records.append(clip)
            } catch Issue.read { unreadable += 1 }
        }
        prepareSearch()
        unreadable += keys.filter { $0.hasPrefix("body/") && !available.contains("clip/" + $0.dropFirst(5)) }.count
        do { initialFolders = try folders() } catch Issue.read { unreadableFolders = true }
        if unreadable > 0 || unreadableFolders { try enterRecovery() }
    }

    // The connection stays on its owner queue. Only the CPU work on independent values is parallel.
    private func prepareSearch() {
        guard records.count > 100,
            records.reduce(0, { $0 + $1.title.utf8.count + ($1.recognized?.utf8.count ?? 0) }) > mebibyte
        else {
            for i in records.indices { records[i].prepareSearch() }
            return
        }
        records = SearchWords.bulkIndex(records) { value in
            var result = value
            result.prepareSearch()
            return result
        }
    }

    private func enterRecovery() throws {
        guard !recovering else { return }
        try vault.protectOriginal()
        var readable = [Clip]()
        for clip in records {
            do {
                guard let payload = try vault.get("body/" + clip.id.uuidString, as: Payload.self),
                    payload.fingerprint == clip.digest
                else { throw Issue.read }
                readable.append(clip)
            } catch Issue.read { unreadable += 1 }
        }
        records = readable
        didEnterRecovery?(records, unreadable)
    }
    func sortOnly(_ sort: Position) {
        records.sort { sort == .created ? $0.created > $1.created : $0.lastUse > $1.lastUse }
    }
    func exportReadable(to url: URL) throws {
        try vault.exportVerified(records, folders: folders(), to: url)
    }
    func folders() throws -> [Folder] {
        if unreadableFolders { return [] }
        return try vault.get("folders", as: [Folder].self) ?? []
    }
    // Opening the library already authenticated and decoded this snapshot to check recovery.
    // Hand it to the first session once. Backups and later reads always go back to the vault.
    func takeInitialFolders() throws -> [Folder] {
        defer { initialFolders = nil }
        return try initialFolders ?? folders()
    }
    func saveFolders(_ folders: [Folder]) throws {
        initialFolders = nil
        try vault.put(folders, at: "folders")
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
                value.fingerprint == row.digest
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

    @discardableResult
    func insert(
        _ body: Payload, prefs: Preferences, date: Date = Date(), thumbnail: Data? = nil, revision: Data? = nil,
        scannedImages: Int? = nil
    ) throws -> UUID? {
        guard !body.items.isEmpty, !body.items.contains(where: \.isEmpty), body.byteCount > 0 else { return nil }
        guard !body.concealed || !prefs.protect, !body.remote || !prefs.excludeRemote, !prefs.excludes(body.source)
        else { return nil }
        guard body.byteCount <= prefs.itemSize * mebibyte else {
            throw Issue.size(body.byteCount, prefs.itemSize * mebibyte)
        }
        let digest = body.fingerprint
        let previous =
            prefs.duplicates == .keep ? nil : records.filter { $0.digest == digest }.max { $0.lastUse < $1.lastUse }
        if previous != nil && prefs.duplicates == .ignore { return nil }
        let order = next()
        var clip =
            previous
            ?? Clip(
                created: order, lastUse: order, date: date, digest: digest, size: 0, title: "", kind: body.kind,
                hidden: body.concealed, source: body.source)
        clip.lastUse = order
        clip.copiedAt = date
        if previous != nil { clip.copyID = UUID() }
        clip.source = body.source
        clip.indexPayload(body)
        if clip.imageRevision != revision || (body.kind == .files && revision == nil) {
            clip.recognized = nil
            clip.thumbnail = nil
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
        if let prior = previous, prior.source == body.source, (mebibyte...16 * mebibyte).contains(body.byteCount),
            try payload(prior.id) == body
        {
            try commit(clip, prefs: prefs)
        } else {
            let key = "body/" + clip.id.uuidString
            let encrypted = try vault.seal(body, id: key)
            clip.size = encrypted.count
            try commit(clip, prefs: prefs, body: encrypted)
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
        guard !clip.hidden, !pinned || !prefs.excludes(clip.source) else { throw Issue.privacy }
        guard pinned != clip.isPinned else { return }
        clip.pinnedAt = pinned ? Date() : nil
        try commit(clip, prefs: prefs)
    }
    func recognize(_ id: UUID, text: String, prefs: Preferences, revision: Data? = nil) throws {
        guard var clip = records.first(where: { $0.id == id }), !clip.hidden, clip.recognized == nil,
            clip.imageRevision == revision
        else { return }
        clip.recognized = String(text.prefix(10000))
        clip.prepareSearch()
        try commit(clip, prefs: prefs)
    }
    func clearDerived() throws {
        var next = records
        try vault.transaction {
            for i in next.indices
            where next[i].recognized != nil || next[i].thumbnail != nil || next[i].imageRevision != nil
                || next[i].scannedImages != nil
            {
                next[i].thumbnail = nil
                next[i].recognized = nil
                next[i].imageRevision = nil
                next[i].scannedImages = nil
                next[i].prepareSearch()
                try vault.put(next[i], at: "clip/" + next[i].id.uuidString)
            }
        }
        records = next
    }
    func apply(_ prefs: Preferences) throws {
        try commit(nil, prefs: prefs)
    }
    func removeForUndo(_ id: UUID, captureID: UUID) throws -> DeletedClip? {
        guard let item = records.first(where: { $0.id == id }), item.captureID == captureID else { throw Issue.changed }
        var undo: DeletedClip?
        if item.supportsUndo {
            undo = try DeletedClip(
                id: id, metadata: vault.seal(item, id: "clip/" + id.uuidString),
                body: vault.seal(payload(id), id: "body/" + id.uuidString))
        }
        try delete(id)
        return undo
    }
    func restore(_ item: DeletedClip, prefs: Preferences) throws {
        var clip = try vault.unseal(item.metadata, at: "clip/" + item.id.uuidString, as: Clip.self)
        guard !clip.hidden, !prefs.excludes(clip.source), !records.contains(where: { $0.id == clip.id }),
            records.count < prefs.maxItems,
            records.reduce(clip.footprint, { $0 + $1.footprint }) <= prefs.maxSize * mebibyte
        else { throw Issue.changed }
        clip.prepareSearch()
        try commit(clip, prefs: prefs, body: item.body)
    }

    func delete(_ id: UUID) throws {
        try vault.transaction { try erase(id) }
        records.removeAll { $0.id == id }
    }
    func deleteCopies(_ captures: Set<UUID>, includingPinned: Bool = false) throws {
        // A scheduled retry may refer to a copy pinned after the failed transaction.
        let ids = Set(records.filter { (includingPinned || !$0.isPinned) && captures.contains($0.captureID) }.map(\.id))
        guard !ids.isEmpty else { return }
        if ids.count == records.count { return try clear() }
        try vault.transaction { for id in ids { try erase(id) } }
        records.removeAll { ids.contains($0.id) }
    }
    var unpinnedCaptures: Set<UUID> { Set(records.lazy.filter { !$0.isPinned }.map(\.captureID)) }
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
        // Reserve count and bytes before trimming, without reordering the macro history.
        let pinned = next.filter(\.isPinned)
        var slots = prefs.maxItems - pinned.count
        var available = prefs.maxSize * mebibyte - pinned.reduce(0) { $0 + $1.footprint }
        guard slots >= 0, available >= 0 else { throw Issue.pinnedLimit }
        var removed = [UUID]()
        var retained = [Clip]()
        for clip in next {
            if clip.isPinned {
                retained.append(clip)
                continue
            }
            let bytes = clip.footprint
            if slots == 0 || bytes > available || (prefs.protect && clip.hidden) {
                removed.append(clip.id)
            } else {
                slots -= 1
                available -= bytes
                retained.append(clip)
            }
        }
        if let updated, removed.contains(updated.id) {
            if !pinned.isEmpty && updated.footprint <= prefs.maxSize * mebibyte { throw Issue.pinnedLimit }
            throw Issue.size(updated.footprint, prefs.maxSize * mebibyte)
        }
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
        let metadata = [title, recognized, indexedText, address, source].compactMap { $0 }.reduce(0) {
            $0 + $1.utf16.count * 2
        }
        return size + (thumbnail?.count ?? 0) + metadata + 1024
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
        let firstCreated = records.map(\.created).min() ?? 1
        let firstUsed = records.map(\.lastUse).min() ?? 1
        guard firstCreated > Int64.min + 1000, firstUsed > Int64.min + 1000 else { throw Issue.read }
        var created = [Int64]()
        var used = [Int64]()
        let maximum = prefs.maxSize * mebibyte
        try vault.transaction {
            try saveFolders(merged)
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
                    if body.kind == .image, prefs.thumbnails, let image = Media.image(body, prefs: prefs) {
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
        records.append(contentsOf: appended)
        return ClipyTransfer(
            folders: merged, folderCount: merged.count - existing.count, historyCount: appended.count,
            skipped: total - appended.count)
    }
}
