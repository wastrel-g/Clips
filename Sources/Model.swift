import CryptoKit
import Darwin
import Foundation
import os

let mebibyte = 1_048_576

enum Issue: LocalizedError {
    case importFile, importOpen, conflict, unavailableFile
    case archiveFormat, fileWrite, fileChanged, processing
    case incomplete(Int, Int)
    case size(Int, Int)
    case busy, recovery, pinnedLimit, queueTarget
    case xml(String)
    case storage, key, read, write, noText, noSelection, changed, tooLarge, format, duplicate, expression, permission,
        missing, target, tooBusy, shortcut, privacy, invalidUpdate
    var errorDescription: String? {
        switch self {
        case .conflict: return tr("hold.only.one.action.key")
        case .busy: return tr("finishing.the.previous.selection")
        case .pinnedLimit:
            return tr("pinned.items.need.more.room.increase")
        case .queueTarget:
            return tr("queue.target.changed")
        case .recovery: return tr("this.library.is.read.only")
        case .xml(let reason): return reason
        case .unavailableFile: return tr("the.original.file.is.unavailable")
        case .archiveFormat: return tr("archive.format")
        case .fileWrite: return tr("file.write")
        case .fileChanged: return tr("file.changed")
        case .processing: return tr("action.failed")
        case .incomplete(let count, let total):
            return tr("group.skipped.only.of.items.available", count, total)
        case .size(let required, let available):
            return tr("size.required.limit", formatBytes(required), formatBytes(available))
        case .importFile: return tr("choose.the.original.clipy.database")
        case .importOpen:
            return tr("quit.clipy.and.retry.with.the")
        case .storage:
            return tr("check.available.space.and.access.to")
        case .key:
            return tr("unlock.keychain.to.access.clips.data")
        case .read: return tr("couldn.t.read.clips.data")
        case .write: return tr("couldn.t.write.to.the.clipboard")
        case .noText: return tr("this.item.has.no.plain.text")
        case .noSelection: return tr("select.an.item")
        case .changed: return tr("the.clipboard.changed")
        case .tooLarge: return tr("the.data.exceeds.the.size.limit")
        case .format:
            return tr("choose.a.clips.or.clipy.xml")
        case .duplicate: return tr("this.shortcut.is.already.in.use")
        case .expression:
            return tr("check.the.placeholders.and.available.text")
        case .permission:
            return tr("automatic.paste.unavailable.press.v")
        case .missing: return tr("item.is.no.longer.available")
        case .target:
            return tr("the.active.application.changed.before.paste")
        case .tooBusy: return tr("item.skipped.because.the.queue.is")
        case .shortcut:
            return tr("another.app.or.macos.is.using")
        case .privacy:
            return tr("protected.by.privacy.preferences")
        case .invalidUpdate:
            return tr("couldn.t.check.for.clips.updates")
        }
    }
}

enum Kind: String, CaseIterable, Codable {
    case text, rtf, rtfd, html, url, files, image, pdf
    var name: String {
        switch self {
        case .text: return tr("text")
        case .rtf: return "RTF"
        case .rtfd: return "RTFD"
        case .html: return "HTML"
        case .url: return tr("link")
        case .files: return tr("files")
        case .image: return tr("image")
        case .pdf: return "PDF"
        }
    }
    var symbol: String {
        switch self {
        case .text: return "textformat"
        case .rtf, .rtfd: return "doc.richtext"
        case .html: return "chevron.left.forwardslash.chevron.right"
        case .url: return "link"
        case .files: return "doc.on.doc"
        case .image: return "photo"
        case .pdf: return "doc"
        }
    }
}
enum DuplicateRule: String, Codable, CaseIterable { case update, keep, ignore }
enum Position: String, Codable, CaseIterable { case created, used }
enum BarStyle: String, Codable, CaseIterable { case normal, filled, hidden }
enum Theme: String, Codable, CaseIterable { case system, light, dark }
enum Verb: String, Codable, CaseIterable {
    case plain, remove, pasteRemove
    var name: String {
        switch self {
        case .plain: return tr("paste.as.plain.text")
        case .remove: return tr("delete.from.history")
        case .pasteRemove: return tr("paste.and.delete")
        }
    }
}
enum KeyMod: String, Codable, CaseIterable {
    case none, command, option, control, shift
    var name: String {
        switch self {
        case .none: return tr("modifier.off")
        case .command: return "⌘ Command"
        case .option: return "⌥ Option"
        case .control: return "⌃ Control"
        case .shift: return "⇧ Shift"
        }
    }
}

struct KeyChord: Hashable, Codable {
    var code: UInt32
    var flags: UInt32
    static let cmd: UInt32 = 256, shift: UInt32 = 512, opt: UInt32 = 2048, ctrl: UInt32 = 4096
    static var standard: [String: KeyChord] {
        [
            "main": .init(code: 9, flags: cmd | shift),
            "history": .init(code: 9, flags: cmd | ctrl),
            "snippets": .init(code: 11, flags: cmd | shift),
            "settings": .init(code: 9, flags: cmd | shift | ctrl | opt),
        ]
    }
    static var actions: [(String, String)] {
        [
            ("main", tr("main.menu")), ("history", tr("history")),
            ("snippets", tr("snippets")), ("edit", tr("snippet.editor")),
            ("settings", tr("settings")), ("clear", tr("action.clear.history")),
            ("pause", tr("pause.and.resume")), ("search", tr("search")),
            ("nextPaste", tr("next.queued.item")), ("cycle", tr("cycle.title")),
        ]
    }
}

struct Preferences: Codable, Equatable {
    var maxItems = 30
    var maxSize = 128
    var itemSize = 64
    var sort = Position.used
    var duplicates = DuplicateRule.update
    var clearOnQuit = false
    var clearEvery = 0
    var automatic = true
    var destinations: [String: PasteRule]?
    var panelScale: Int?
    var monoPreview: Bool?
    var syntaxColors: Bool?
    var quickActions: Bool?
    var economicalPolling: Bool?
    var fontStep: Int { min(6, max(-2, panelScale ?? 0)) }
    var rememberSnippets = false
    var confirmClear = true
    var clearMenu = true
    var icon = BarStyle.normal
    var theme = Theme.system
    // 1.0.4 rejects unknown enum values. Preserve its wire field and put new
    // choices in an optional field ignored by the old synthesized decoder.
    private var legacyLanguage = Language.automatic
    private var interfaceLanguage: Language?
    // Older builds decode interfaceLanguage as a closed enum. Send them
    // "automatic" and keep newer identifiers in an optional string.
    private var additionalLanguage: String?
    var language: Language {
        get { additionalLanguage.flatMap(Language.init(rawValue:)) ?? interfaceLanguage ?? legacyLanguage }
        set {
            let legacy = [Language.automatic, .ru, .en].contains(newValue)
            legacyLanguage = legacy ? newValue : .automatic
            interfaceLanguage = legacy || newValue == .fa ? nil : newValue
            additionalLanguage = newValue == .fa ? newValue.rawValue : nil
        }
    }
    private enum CodingKeys: String, CodingKey {
        case legacyLanguage = "language"
        case interfaceLanguage, additionalLanguage, destinations, panelScale, monoPreview, syntaxColors, quickActions,
            economicalPolling
        case maxItems, maxSize, itemSize, sort, duplicates, clearOnQuit, clearEvery, automatic, rememberSnippets,
            confirmClear, clearMenu, icon, theme, enabled, protect, excludeRemote, screenshots, ocr, excluded,
            inlineCount, folderSize, titleLength, tooltips, tipLength, icons, menuIconSize, numbers, startZero,
            numericShortcuts, snippetsFirst, firstSelected, useSearch, thumbnails, thumbWidth, thumbHeight, colors,
            bareHex, cssNames, modifiers, shortcuts, checkEvery, updateDirectory, lastChecked, pausedUntil, schema,
            localOnly, skipUnattributedScreenshots
    }
    var enabled = Set(Kind.allCases)
    var protect = true
    var excludeRemote = false
    var screenshots = false
    var ocr = true
    var excluded: [String: String] = [
        "com.apple.Passwords": "Passwords", "com.apple.keychainaccess": "Keychain Access",
        "com.1password.1password": "1Password", "com.agilebits.onepassword7": "1Password 7",
        "com.bitwarden.desktop": "Bitwarden", "org.keepassxc.keepassxc": "KeePassXC",
    ]
    var inlineCount = 10
    var folderSize = 10
    static let defaultTitleLength = 42
    var titleLength = Self.defaultTitleLength
    var tooltips = true
    var tipLength = 200
    var icons = false
    var menuIconSize = 16
    var numbers = true
    var startZero = false
    var numericShortcuts = false
    var snippetsFirst = false
    var firstSelected = true
    var useSearch = true
    var thumbnails = true
    var thumbWidth = 72
    var thumbHeight = 32
    var colors = true
    var bareHex = true
    var cssNames = false
    var modifiers: [String: KeyMod] = ["plain": .command]
    var shortcuts = KeyChord.standard
    var checkEvery = 0
    var updateDirectory: URL?
    var lastChecked: Date?
    var pausedUntil: Date?
    // Optional additions keep preferences from 1.0.x decodable.
    var schema: Int? = 2
    var localOnly: Bool?
    var skipUnattributedScreenshots: Bool?

    func modifier(for verb: Verb) -> KeyMod { modifiers[verb.rawValue] ?? .none }

    mutating func setModifier(_ value: KeyMod, for verb: Verb) throws {
        if value != .none && Verb.allCases.contains(where: { $0 != verb && modifier(for: $0) == value }) {
            throw Issue.duplicate
        }
        modifiers[verb.rawValue] = value
    }

    func action(_ keys: Set<KeyMod>) throws -> Verb? {
        let active = keys.subtracting([.none])
        guard active.count <= 1 else { throw Issue.conflict }
        guard let key = active.first else { return nil }
        let matches = Verb.allCases.filter { modifier(for: $0) == key }
        guard matches.count <= 1 else { throw Issue.duplicate }
        return matches.first
    }
    mutating func normalize() {
        maxItems = max(1, min(maxItems, 1000))
        maxSize = max(8, min(maxSize, 4096))
        itemSize = min(maxSize, max(1, min(itemSize, 128)))
        menuIconSize = min(32, max(12, menuIconSize))
        if !enabled.contains(.image) { screenshots = false }
        inlineCount = min(100, max(0, inlineCount))
        folderSize = min(100, max(1, folderSize))
        titleLength = min(1000, max(1, titleLength))
        tipLength = min(10000, max(1, tipLength))
        thumbWidth = min(512, max(1, thumbWidth))
        thumbHeight = min(512, max(1, thumbHeight))
        if shortcuts["settings"] == nil { shortcuts["settings"] = KeyChord.standard["settings"] }
        var seen = Set<KeyMod>()
        for verb in Verb.allCases where !seen.insert(modifier(for: verb)).inserted {
            modifiers[verb.rawValue] = KeyMod.none
        }
    }
    var paused: Bool { (pausedUntil ?? .distantPast) > Date() }
}

struct Flavor: Codable, Equatable {
    let type: String
    let bytes: Data
    init(_ type: String, _ bytes: Data) {
        self.type = type
        self.bytes = bytes
    }
}
struct Payload: Codable, Equatable {
    var items: [[Flavor]]
    var source: String?
    // Absent for legacy and single-origin copies. Order matches items exactly.
    var itemSources: [String]?
    var concealed: Bool
    var remote: Bool

    init(_ items: [[Flavor]], source: String? = nil, concealed: Bool = false, remote: Bool = false) {
        self.items = items
        self.source = source
        self.concealed = concealed
        self.remote = remote
    }
    init(text: String, concealed: Bool = false) {
        self.init([[Flavor("public.utf8-plain-text", Data(text.utf8))]], concealed: concealed)
    }
    func source(at index: Int) -> String? {
        guard let itemSources, itemSources.indices.contains(index) else { return source }
        return itemSources[index]
    }

    // Also used by the portable archive. A prefix is not an identity:
    // two different sources can share all their initial characters.
    static let sourceByteLimit = 1024
    var validSources: Bool {
        guard let itemSources else { return true }
        return items.count > 1 && itemSources.count == items.count
            && itemSources.allSatisfy { $0.utf8.count <= Self.sourceByteLimit }
    }

    // A duplicate may reuse an encrypted body only if the pasteboard
    // representations, including the original UTF-8 markers, are identical.
    func matchesStoredBody(_ other: Payload) -> Bool {
        guard self == other, (source ?? "").utf8.elementsEqual((other.source ?? "").utf8) else { return false }
        if let itemSources, let prior = other.itemSources {
            return zip(itemSources, prior).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
        }
        return true
    }

    func isExcluded(by prefs: Preferences) -> Bool {
        prefs.excludes(source) || itemSources?.contains(where: prefs.excludes) == true
    }

    /// Per-copy limits count the bytes of all accepted representations, without storage overhead.
    var byteCount: Int { items.reduce(0) { $0 + $1.reduce(0) { $0 + $1.bytes.count } } }
    var fingerprint: Data {
        var hash = SHA256()
        func addLength(_ n: Int) {
            var n = UInt64(n).bigEndian
            withUnsafeBytes(of: &n) { hash.update(bufferPointer: $0) }
        }
        addLength(concealed ? 1 : 0)
        addLength(remote ? 1 : 0)
        for group in items {
            addLength(group.count)
            let ordered = group.count > 1 ? group.sorted(by: { $0.type < $1.type }) : group
            for f in ordered {
                var type = f.type
                type.withUTF8 { bytes in
                    addLength(bytes.count)
                    hash.update(bufferPointer: UnsafeRawBufferPointer(bytes))
                }
                addLength(f.bytes.count)
                hash.update(data: f.bytes)
            }
        }
        return Data(hash.finalize())
    }
}

extension Data {
    /// Search only already-folded, immutable bytes. Each candidate starts
    /// at a position where the entire needle fits, including on sliced Data.
    func containsSearchBytes(_ needle: Data) -> Bool {
        guard !needle.isEmpty, count >= needle.count else { return false }
        // Foundation can trap on a one-byte needle whose Data slice
        // starts above zero. The first memchr hit is already final here.
        if count < 256 && needle.count > 1 { return range(of: needle) != nil }
        return withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            needle.withUnsafeBytes { (query: UnsafeRawBufferPointer) in
                guard let base = bytes.baseAddress, let value = query.baseAddress else { return false }
                let positions = bytes.count - query.count + 1
                var offset = 0
                // Try the leading and trailing byte, once each. Fall back
                // to Foundation for repetitive input, skipping proven misses.
                for anchor in [0, query.count - 1] {
                    let start = base + offset + anchor
                    guard let next = memchr(start, Int32(query[anchor]), positions - offset) else { return false }
                    let matched = offset + start.distance(to: UnsafeRawPointer(next))
                    if memcmp(base + matched, value, query.count) == 0 { return true }
                    offset = matched + 1
                    if offset == positions { return false }
                }
                return range(of: needle, in: (startIndex + offset)..<endIndex) != nil
            }
        }
    }
}

/// A query is normalized just once. The index exists only in memory and excludes protected clips.
struct SearchWords {
    struct Word {
        let text: String
        let folded: Data
        let canPrefilter: Bool
    }
    let parts: [Word]
    init(_ query: String) {
        parts = query.split(whereSeparator: \.isWhitespace).map {
            let word = String($0)
            return Word(text: word, folded: Self.normalize(word), canPrefilter: Self.canPrefilter(word))
        }
    }
    // Resolve localized type names once per kind for this query. The
    // remaining terms must all match the clip or its extended text.
    func terms(for kind: Kind, cache: inout [Kind: [Word]]) -> [Word] {
        if let terms = cache[kind] { return terms }
        let title = kind.name
        let terms = parts.filter { $0.folded.isEmpty || !title.localizedStandardContains($0.text) }
        cache[kind] = terms
        return terms
    }

    // Width and diacritic folding are identities only on this fast path.
    // Test the whole UTF-8 buffer, including the last partial word.
    private static func ascii(_ buffer: UnsafeBufferPointer<UInt8>) -> Bool {
        let raw = UnsafeRawBufferPointer(buffer)
        var i = 0
        while i + 8 <= raw.count {
            let block = raw.loadUnaligned(fromByteOffset: i, as: UInt64.self)
            guard block & 0x8080_8080_8080_8080 == 0 else { return false }
            i += 8
        }
        while i < raw.count {
            if raw[i] >= 128 { return false }
            i += 1
        }
        return true
    }

    static func normalize(_ text: String) -> Data {
        var copy = text
        if copy.withUTF8(ascii) { return Data(copy.lowercased().utf8) }
        return Data(
            text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).utf8)
    }

    // Localized matching also handles compatibility forms (e.g. ① and 1), combining
    // marks and variation selectors. Reject by bytes only for simple text on both sides.
    static func canPrefilter(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy {
            switch $0.value {
            case 0...127, 0x410...0x44f, 0x401, 0x451, 0xab, 0xbb, 0x2013, 0x2014: return true
            default: return false
            }
        }
    }

    static func bulkIndex<Item: Sendable, Output: Sendable>(
        _ items: [Item], transform: @Sendable (Item) -> Output
    ) -> [Output] {
        let pieces = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount))
        let chunks = OSAllocatedUnfairLock(initialState: [[Output]](repeating: [], count: pieces))
        DispatchQueue.concurrentPerform(iterations: pieces) { index in
            let low = items.count * index / pieces
            let high = items.count * (index + 1) / pieces
            let part = items[low..<high].map(transform)
            chunks.withLock { $0[index] = part }
        }
        return chunks.withLock { $0 }.flatMap { $0 }
    }
}

struct Clip: Identifiable, Codable, Equatable {
    var id = UUID()
    var created: Int64
    var lastUse: Int64
    var date: Date
    var digest: Data
    var size: Int
    var title: String
    var kind: Kind
    var hidden: Bool
    var source: String?
    var additionalSources: [String]?
    var thumbnail: Data?
    var recognized: String?
    var ocrBytes: Int?
    var textContinues: Bool?
    var needsFullSearch: Bool { !hidden && (textContinues == true || ocrBytes != nil) }
    var copiedAt: Date?
    // Kept in encrypted metadata. Pinning never changes the history ranks used by templates.
    var pinnedAt: Date?
    var tags: [String]?
    var collections: [String]?
    var isPinned: Bool { !hidden && pinnedAt != nil }
    // A repeat may reuse the row ID. A pending removal applies only to the copy that was seen.
    var copyID: UUID?
    var captureID: UUID { copyID ?? id }
    var supportsUndo: Bool { !hidden && footprint <= 16 * mebibyte }
    // A destination can request a plain rendition of rich or grouped data.
    // Verifying that rendition cannot confirm the original representations.
    var canVerifyPaste: Bool {
        supportsUndo && !isPinned && kind == .text && objectCount == 1 && formats == nil
    }
    var imageRevision: Data?
    var imageItems: [Int]?
    var scannedImages: Int?
    var objectCount: Int?
    var offersPlain: Bool?
    var address: String?
    var indexedText: String?
    var groupKinds: [Kind]?
    var formats: [Kind]?
    private(set) var searchIndex: Data?
    private var firstLine: String?
    private var defaultTitle: String?
    var supportsPlain: Bool { offersPlain ?? [.text, .rtf, .url].contains(kind) }
    var searchBody: String {
        [title, indexedText, address, recognized, source].compactMap { $0 }.joined(separator: "\n")
    }
    var typeLabel: String {
        if hidden { return label }
        guard let count = objectCount, count > 1 else { return kind.name }
        return "\(count) " + (groupKinds ?? [kind]).map(\.name).joined(separator: ", ")
    }

    func isExcluded(by prefs: Preferences) -> Bool {
        prefs.excludes(source) || additionalSources?.contains(where: prefs.excludes) == true
    }

    mutating func indexPayload(_ payload: Payload) {
        additionalSources = payload.itemSources.map { Set($0).filter { $0 != source }.sorted() }
        guard !hidden else { return }
        let info = payload.indexDetails
        title = info.title
        textContinues = info.more
        offersPlain = info.plain
        objectCount = payload.items.count
        address = info.address
        indexedText = info.other
        groupKinds = info.kinds
        let all = Set(payload.items.joined().compactMap { BoardType($0.type).kind })
        formats = all.count > 1 ? Kind.allCases.filter { all.contains($0) } : nil
        let images = Media.candidates(payload)
        imageItems = images.isEmpty ? nil : images
    }
    private enum CodingKeys: String, CodingKey {
        case id, created, lastUse, date, digest, size, title, kind, hidden, source, additionalSources, thumbnail,
            recognized
        case copiedAt, pinnedAt, copyID, imageRevision, imageItems, scannedImages, objectCount, offersPlain, address,
            indexedText, ocrBytes, textContinues, tags, collections,
            groupKinds, formats
    }

    mutating func prepareSearch() {
        guard !hidden else {
            searchIndex = nil
            firstLine = nil
            defaultTitle = nil
            return
        }
        if textContinues == nil {
            // 1.1.0 stored only the first 10,000 characters, with no truncation flag.
            textContinues = [title, indexedText].compactMap { $0 }.contains {
                $0.utf8.count >= 10000 && $0.count >= 10000
            }
        }
        searchIndex = SearchWords.normalize(searchBody)
        firstLine = Self.line(title)
        // The panel commonly displays the same rows after each keystroke.
        // Keep only the rendered default beside the original first line.
        defaultTitle = firstLine?.clipped(Preferences.defaultTitleLength)
    }
    private static func line(_ value: String) -> String? {
        // A whole single-line title can share the original string. Avoid
        // decoding every grapheme just to rediscover its final index.
        if let first = value.first, !first.isWhitespace,
            value.utf8.allSatisfy({ $0 < 128 && !(10...13).contains($0) })
                || value.rangeOfCharacter(from: .newlines) == nil
        {
            return value
        }
        let line = value.drop(while: \.isWhitespace).prefix { !$0.isNewline }
        return line.isEmpty ? nil : String(line)
    }
    var label: String {
        if hidden { return tr("confidential.item") }
        if let firstLine { return firstLine }
        if searchIndex != nil { return kind.name }
        return Self.line(title) ?? kind.name
    }
    func displayTitle(_ length: Int) -> String {
        if !hidden, length == Preferences.defaultTitleLength, let defaultTitle { return defaultTitle }
        return label.clipped(length)
    }
    var icon: String { hidden ? "lock" : kind.symbol }
    func matches(_ words: SearchWords) -> Bool {
        var cache = [Kind: [SearchWords.Word]]()
        return matches(words, kinds: &cache)
    }

    func matches(_ words: SearchWords, kinds: inout [Kind: [SearchWords.Word]]) -> Bool {
        guard !words.parts.isEmpty else { return true }
        guard !hidden else { return false }
        return matchesTerms(words.terms(for: kind, cache: &kinds))
    }

    func matchesTerms(_ terms: [SearchWords.Word]) -> Bool {
        guard !hidden else { return false }
        let body = searchIndex ?? SearchWords.normalize(searchBody)
        return terms.allSatisfy { body.containsSearchBytes($0.folded) }
    }
}
struct Snippet: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var text = ""
    var enabled = true
    var macros = false
    var shortcut: KeyChord?
    var hotKeyID: String { "snippet." + id.uuidString }
}
struct Folder: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var enabled = true
    var shortcut: KeyChord?
    var snippets: [Snippet] = []
    var parentID: UUID?
    var displayName: String {
        guard name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return name }
        let fallback = tr("untitled")
        if let item = snippets.first(where: { !$0.name.isEmpty }) {
            return fallback + " (" + item.name.clipped(24) + ")"
        }
        return fallback
    }
    var hotKeyID: String { "folder." + id.uuidString }
}
extension String {
    func shortened(_ limit: Int) -> String {
        guard limit > 0 else { return "" }
        if utf8.count <= limit { return self }
        return String(prefix(limit))
    }
}

extension Preferences {
    // Limits and policies changed while using temporary history never trim the old database.
    mutating func restoreRetention(_ old: Preferences) {
        maxItems = old.maxItems
        maxSize = old.maxSize
        itemSize = old.itemSize
        clearEvery = old.clearEvery
        clearOnQuit = old.clearOnQuit
        protect = old.protect
    }
}
