import AppKit
import CommonCrypto
import CryptoKit

enum ArchivePart: String, Codable, CaseIterable {
    case settings, snippets, tags, collections, filters, pins, history

    static let recommended: Set<Self> = [.settings, .snippets, .tags, .collections, .filters]
    var title: String {
        switch self {
        case .settings: return tr("settings")
        case .snippets: return tr("snippets")
        case .tags: return tr("labels.tags")
        case .collections: return tr("labels.collections")
        case .filters: return tr("filter.saved")
        case .pins: return tr("archive.pins")
        case .history: return tr("archive.history")
        }
    }
}

/// A positive list. Never serialize the actual Preferences, login state, privacy
/// policy, excluded apps, paths, credentials or automatic paste permissions.
struct PortableSettings: Codable, Equatable {
    var theme: Theme
    var language: Language
    // A replacement may be rolled back while a presentation is still staged.
    private var additionalLanguage: String?
    var shortcuts: [String: KeyChord]
    var switches: [String: Bool]
    var sizes: [String: Int]

    private static var flags: [String: WritableKeyPath<Preferences, Bool>] {
        [
            "tooltips": \.tooltips, "icons": \.icons, "numbers": \.numbers, "zero": \.startZero,
            "numeric": \.numericShortcuts, "first": \.firstSelected, "snippets": \.snippetsFirst,
            "search": \.useSearch, "colors": \.colors, "hex": \.bareHex, "css": \.cssNames, "clear": \.clearMenu,
        ]
    }
    private static var dimensions: [String: WritableKeyPath<Preferences, Int>] {
        [
            "rows": \.inlineCount, "folder": \.folderSize, "title": \.titleLength, "tip": \.tipLength,
            "icon": \.menuIconSize, "width": \.thumbWidth, "height": \.thumbHeight,
        ]
    }
    var fontStep: Int
    var mono, highlight, quick: Bool?

    init(_ p: Preferences) {
        theme = p.theme
        language = p.language == .fa ? .automatic : p.language
        additionalLanguage = p.language == .fa ? p.language.rawValue : nil
        shortcuts = p.shortcuts
        switches = Self.flags.mapValues { p[keyPath: $0] }
        sizes = Self.dimensions.mapValues { p[keyPath: $0] }
        fontStep = p.fontStep
        mono = p.monoPreview
        highlight = p.syntaxColors
        quick = p.quickActions
    }

    func apply(to current: Preferences, replace: Bool, trusted: Bool) -> Preferences {
        var next = current
        let standard = Preferences()
        for (key, path) in Self.flags where replace || current[keyPath: path] == standard[keyPath: path] {
            if let value = switches[key] { next[keyPath: path] = value }
        }
        for (key, path) in Self.dimensions where replace || current[keyPath: path] == standard[keyPath: path] {
            if let value = sizes[key] { next[keyPath: path] = value }
        }
        if replace || current.language == standard.language {
            next.language = additionalLanguage.flatMap(Language.init(rawValue:)) ?? language
        }
        if replace || current.theme == standard.theme { next.theme = theme }
        if replace || current.fontStep == 0 { next.panelScale = fontStep }
        if replace || current.monoPreview == nil { next.monoPreview = mono }
        if replace || current.syntaxColors == nil { next.syntaxColors = highlight }
        if replace || current.quickActions == nil { next.quickActions = quick }
        if trusted {
            if replace {
                next.shortcuts = shortcuts
            } else {
                for (id, chord) in shortcuts where next.shortcuts[id] == nil && !next.shortcuts.values.contains(chord) {
                    next.shortcuts[id] = chord
                }
            }
        }
        next.normalize()
        return next
    }
}

extension Payload {
    // Match Finder entries by the same representation on both Macs. Local
    // extra representations must neither enter the archive nor cause a duplicate.
    var portable: Payload {
        var result = self
        result.items = items.map { group in
            if let file = group.first(where: { $0.type == BoardType.fileURL.rawValue }) { return [file] }
            return group
        }
        return result
    }
}

struct ArchiveItem: Codable {
    let digest: Data
    var body: Payload?
    var date: Date?
    var pin: Date?
    var tags: [String]?
    var collections: [String]?

    func validate() throws {
        guard digest.count == 32 else { throw Issue.format }
        for values in [tags, collections].compactMap({ $0 }) {
            guard values.count <= 64, Set(values).count == values.count else { throw Issue.format }
            for name in values { guard try Names.checked(name) == name else { throw Issue.format } }
        }
        guard let body else {
            guard date == nil, pin == nil else { throw Issue.format }
            return
        }
        guard !body.concealed, !body.remote, !body.items.isEmpty, body.items.count <= 1000,
            body.byteCount <= 128 * mebibyte, (body.source?.utf8.count ?? 0) <= Payload.sourceByteLimit,
            body.validSources,
            date != nil, body.fingerprint == digest
        else { throw Issue.format }
        for group in body.items {
            guard !group.isEmpty, group.count <= 32, Set(group.map(\.type)).count == group.count else {
                throw Issue.format
            }
            for item in group {
                let t = BoardType(item.type)
                guard t.kind != nil, t.canonical == t, t != .legacyFiles, !item.bytes.isEmpty else {
                    throw Issue.format
                }
                if t == .fileURL {
                    guard group.count == 1, item.bytes.count <= 32768, Payload.localFile(item.bytes) != nil else {
                        throw Issue.format
                    }
                }
            }
        }
    }
}

struct PortableArchive: Codable {
    let parts: Set<ArchivePart>
    var settings: PortableSettings?
    var folders: [Folder]?
    var filters: [SavedFilter]?
    var items = [ArchiveItem]()

    func validate() throws {
        guard !parts.isEmpty, (settings != nil) == parts.contains(.settings),
            (folders != nil) == parts.contains(.snippets), (filters != nil) == parts.contains(.filters),
            items.count <= 1000
        else { throw Issue.format }
        if let settings {
            let ids = Set(KeyChord.actions.map(\.0))
            guard Set(settings.shortcuts.keys).isSubset(of: ids),
                Set(settings.shortcuts.values).count == settings.shortcuts.count,
                settings.shortcuts["settings"] != nil, settings.switches.count <= 32, settings.sizes.count <= 32,
                (-2...6).contains(settings.fontStep)
            else { throw Issue.format }
        }
        if let filters { try SavedFilter.validate(filters) }
        if let folders {
            guard folders.count <= 10000, folders.reduce(0, { $0 + $1.snippets.count }) <= 50000 else {
                throw Issue.tooLarge
            }
            try FolderTree.validate(folders)
        }
        for item in items {
            guard item.tags == nil || parts.contains(.tags), item.collections == nil || parts.contains(.collections),
                item.body == nil || parts.contains(item.pin == nil ? .history : .pins)
            else { throw Issue.format }
            try item.validate()
        }
    }

    struct Stats {
        var duplicates = 0
        var conflicts = 0
        var unmatched = 0
        var counts: [ArchivePart: Int] = [:]
    }
    func inspect(digests: Set<Data>, existing: [Folder], saved: [SavedFilter], prefs: Preferences) -> Stats {
        let merge = FolderMerge(existing: existing, incoming: folders ?? [], shortcuts: prefs.shortcuts)
        var s = Stats()
        s.duplicates = merge.duplicates
        s.conflicts = merge.conflicts + merge.omitted.count
        s.counts[.settings] = settings == nil ? 0 : 1
        s.counts[.snippets] = folders?.reduce(0, { $0 + $1.snippets.count }) ?? 0
        s.counts[.filters] = filters?.count ?? 0
        for filter in filters ?? [] {
            if let prior = saved.first(where: { $0.name.lowercased() == filter.name.lowercased() }) {
                if filter.query == prior.query && filter.criteria == prior.criteria {
                    s.duplicates += 1
                } else {
                    s.conflicts += 1
                }
            }
        }
        var seen = digests
        for item in items {
            if item.body != nil {
                if !seen.insert(item.digest).inserted { s.duplicates += 1 }
                s.counts[item.pin == nil ? .history : .pins, default: 0] += 1
                if item.body?.isExcluded(by: prefs) == true { s.conflicts += 1 }
            } else if !seen.contains(item.digest) {
                s.unmatched += 1
            }
            s.counts[.tags, default: 0] += item.tags?.count ?? 0
            s.counts[.collections, default: 0] += item.collections?.count ?? 0
        }
        return s
    }
}

/// Fixed authenticated header v1: magic, version, KDF ID, cipher ID, reserved,
/// BE iteration count and 128 random salt bits. AES.GCM supplies a fresh nonce.
enum ArchiveCipher {
    static let limit = 192 * mebibyte
    private static let rounds: UInt32 = 600_000
    private static var header: Data {
        var bytes = Data("ClipsMac".utf8)
        bytes.append(contentsOf: [1, 1, 1, 0])
        withUnsafeBytes(of: rounds.bigEndian) { bytes.append(contentsOf: $0) }
        return bytes
    }
    private static func derive(_ password: String, salt: Data) throws -> SymmetricKey {
        guard password.count >= 10, password.utf8.count <= 1024, salt.count == 16 else {
            throw Issue.xml(tr("archive.passwordLength"))
        }
        var result = Data(count: 32)
        defer { result.resetBytes(in: 0..<result.count) }
        let status = password.withCString { pass in
            salt.withUnsafeBytes { (s: UnsafeRawBufferPointer) in
                result.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2), pass, password.utf8.count,
                        s.bindMemory(to: UInt8.self).baseAddress, s.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        rounds, buffer.bindMemory(to: UInt8.self).baseAddress, buffer.count)
                }
            }
        }
        guard status == kCCSuccess else { throw Issue.key }
        return SymmetricKey(data: result)
    }

    static func seal(_ archive: PortableArchive, password: String) throws -> Data {
        try archive.validate()
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let key = try derive(password, salt: salt)
        let prefix = header + salt
        var bytes = try JSONEncoder().encode(archive)
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        guard bytes.count <= limit - prefix.count - 28 else { throw Issue.tooLarge }
        guard let cipher = try AES.GCM.seal(bytes, using: key, authenticating: prefix).combined else {
            throw Issue.write
        }
        return prefix + cipher
    }
    static func open(_ input: Data, password: String) throws -> PortableArchive {
        guard input.count <= limit else { throw Issue.tooLarge }
        let offset = header.count + 16
        guard input.count > offset + 28, input.starts(with: header) else { throw Issue.format }
        let prefix = input.prefix(offset)
        let key = try derive(password, salt: Data(prefix.suffix(16)))
        var bytes: Data
        do {
            let box = try AES.GCM.SealedBox(combined: input.dropFirst(offset))
            bytes = try AES.GCM.open(box, using: key, authenticating: prefix)
        } catch { throw Issue.xml(tr("archive.invalid")) }
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        guard let archive = try? JSONDecoder().decode(PortableArchive.self, from: bytes) else { throw Issue.format }
        try archive.validate()
        return archive
    }

    static func read(from url: URL, password: String) throws -> PortableArchive {
        guard let stamp = FileStamp(url.path), stamp.size > 0 else { throw Issue.format }
        guard stamp.size <= limit else { throw Issue.tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let bytes = try handle.read(upToCount: limit + 1), bytes.count == stamp.size,
            FileStamp(url.path) == stamp
        else { throw Issue.read }
        return try open(bytes, password: password)
    }
}

struct ArchiveChoice: Sendable {
    let parts: Set<ArchivePart>
    var replace = false
    var trusted = false
}

struct ArchiveResult: Sendable {
    let folders: [Folder]
    let settings: Preferences
    let records: [Clip]
    let filters: [SavedFilter]
    let added: Int
    let skipped: Int
}
