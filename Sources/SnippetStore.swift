import Foundation

/// The encrypted manifest contains only folder properties, relationships and ordered IDs.
/// Even the names remain encrypted. Each snippet is authenticated against its own opaque key.
struct SnippetStore {
    private struct Entry: Codable {
        var folder: Folder
        // UUIDs in canonical byte order, without one plist string per snippet.
        let order: Data
        static let width = MemoryLayout<uuid_t>.size
        var count: Int { order.count / Self.width }

        init(_ value: Folder) {
            folder = value
            folder.snippets = []
            var bytes = Data(capacity: value.snippets.count * Self.width)
            for item in value.snippets { withUnsafeBytes(of: item.id.uuid) { bytes.append(contentsOf: $0) } }
            order = bytes
        }
    }
    private static let manifest = "snippets/order"
    static let prefix = "item/"
    private static func key(_ id: UUID) -> String { prefix + id.uuidString }
    private let vault: Vault
    private(set) var current = [Folder]()
    private(set) var active = false
    private var confirmed = false

    init(_ vault: Vault) { self.vault = vault }

    mutating func load(keys: Set<String>) throws {
        active = vault.schema == 2
        current = try read(keys: keys)
    }

    func read(keys: Set<String>? = nil) throws -> [Folder] {
        let known = try keys ?? Set(vault.keys())
        guard try vault.hasSnippetTable() == active else { throw Issue.read }
        let result: [Folder]
        if active {
            guard !known.contains("folders"), let entries = try vault.get(Self.manifest, as: [Entry].self) else {
                throw Issue.read
            }
            let count = entries.reduce(0) { $0 + $1.count }
            var remaining = try vault.readSnippets(expected: count)
            result = try entries.map { entry in
                var folder = entry.folder
                guard folder.snippets.isEmpty, entry.order.count.isMultiple(of: Entry.width) else { throw Issue.read }
                folder.snippets = try entry.order.withUnsafeBytes { bytes in
                    try (0..<entry.count).map { offset in
                        let id = UUID(uuid: bytes.loadUnaligned(fromByteOffset: offset * Entry.width, as: uuid_t.self))
                        guard let item = remaining.removeValue(forKey: id) else { throw Issue.read }
                        return item
                    }
                }
                return folder
            }
            guard remaining.isEmpty else { throw Issue.read }
        } else {
            guard !known.contains(Self.manifest), !known.contains(where: { $0.hasPrefix(Self.prefix) }) else {
                throw Issue.read
            }
            result = try vault.get("folders", as: [Folder].self) ?? []
        }
        do { try FolderTree.validate(result) } catch { throw Issue.read }
        return result
    }

    /// This is deliberately separate from opening the vault. The previous binary can
    /// still resume until it accepts the new process and removes its staging folder.
    mutating func activate() throws {
        guard !active else { return }
        // A history-only database needs no migration until a snippet is saved.
        // Leave even unverified bodies byte-for-byte unchanged on open.
        if current.isEmpty {
            confirmed = true
            return
        }
        let folders = current
        var trial = self
        trial.active = true
        try vault.transaction {
            try vault.createSnippetTable()
            try vault.put(folders.map(Entry.init), at: Self.manifest)
            for folder in folders {
                for item in folder.snippets { try vault.put(item, at: Self.key(item.id)) }
            }
            try vault.remove("folders")
            try vault.put([2], at: "version")
            guard try trial.read() == folders else { throw Issue.read }
        }
        vault.didActivateSnippets()
        active = true
    }

    /// Called within the caller's transaction. Only advance the in-memory baseline
    /// after COMMIT, including for imports which can fail after writing the snippets.
    func write(_ value: [Folder]) throws {
        if !active {
            guard confirmed else {
                try FolderTree.validate(value)
                try vault.put(value, at: "folders")
                return
            }
            try vault.createSnippetTable()
            try vault.remove("folders")
            try vault.put([2], at: "version")
        }
        var structural = !active || current.count != value.count
        var edits = [Snippet]()
        if !structural {
            for (old, new) in zip(current, value) {
                guard old.id == new.id, old.name == new.name, old.enabled == new.enabled,
                    old.shortcut == new.shortcut, old.parentID == new.parentID,
                    old.snippets.count == new.snippets.count
                else {
                    structural = true
                    break
                }
                if old.snippets == new.snippets { continue }
                for (a, b) in zip(old.snippets, new.snippets) where a != b {
                    if a.id != b.id {
                        structural = true
                        break
                    }
                    edits.append(b)
                }
                if structural { break }
            }
        }
        if structural {
            try FolderTree.validate(value)
            var remaining = Dictionary(uniqueKeysWithValues: current.flatMap(\.snippets).map { ($0.id, $0) })
            edits.removeAll(keepingCapacity: true)
            for folder in value {
                for item in folder.snippets where remaining.removeValue(forKey: item.id) != item {
                    edits.append(item)
                }
            }
            try vault.put(value.map(Entry.init), at: Self.manifest)
            for key in remaining.keys { try vault.remove(Self.key(key)) }
        }
        for item in edits { try vault.put(item, at: Self.key(item.id)) }
    }

    mutating func committed(_ value: [Folder]) {
        current = value
        if confirmed && !active {
            vault.didActivateSnippets()
            active = true
        }
    }
}
