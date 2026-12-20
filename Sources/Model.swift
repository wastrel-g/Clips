import CryptoKit
import Foundation
import os

enum Language: String, Codable, CaseIterable {
    case automatic, ru, en
    private static let state = OSAllocatedUnfairLock(initialState: Language.automatic)
    static var current: Language {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
    static var russian: Bool {
        current == .ru || (current == .automatic && Locale.preferredLanguages.first?.hasPrefix("ru") == true)
    }
}

func localized(_ ru: String, _ en: String) -> String { Language.russian ? ru : en }
let mebibyte = 1_048_576

enum Issue: LocalizedError {
    case importFile, importOpen, conflict, unavailableFile
    case incomplete(Int, Int)
    case size(Int, Int)
    case busy, recovery, pinnedLimit, queueTarget
    case xml(String)
    case storage, key, read, write, noText, noSelection, changed, tooLarge, format, duplicate, expression, permission,
        missing, target, tooBusy, shortcut, privacy, invalidUpdate
    var errorDescription: String? {
        switch self {
        case .conflict: return localized("Оставьте одну клавишу действия", "Hold only one action key")
        case .busy: return localized("Дождитесь завершения выбора", "Finishing the previous selection")
        case .pinnedLimit:
            return localized(
                "Закреплённым записям нужно место. Увеличьте лимит истории или открепите запись",
                "Pinned items need more room. Increase the history limits or unpin an item.")
        case .queueTarget:
            return localized(
                "Приложение сменилось. Вернитесь в прежнее окно или выберите «Продолжить здесь» в Clips",
                "The app changed. Return to the original app or choose “Continue here” in Clips.")
        case .recovery: return localized("Библиотека открыта только для чтения", "This library is read-only")
        case .xml(let reason): return reason
        case .unavailableFile: return localized("Исходный файл недоступен", "The original file is unavailable")
        case .incomplete(let count, let total):
            return localized(
                "Группа пропущена. Доступно \(count) из \(total)",
                "Group skipped. Only \(count) of \(total) items available")
        case .size(let required, let available):
            return localized(
                "Нужно \(required) байт. Лимит \(available) байт", "Needs \(required) bytes. Limit \(available) bytes")
        case .importFile: return localized("Выберите исходную базу Clipy", "Choose the original Clipy database")
        case .importOpen:
            return localized(
                "Закройте Clipy и повторите перенос из исходной базы", "Quit Clipy and retry with the original database"
            )
        case .storage:
            return localized(
                "Проверьте свободное место и доступ Clips к хранилищу",
                "Check available space and access to Clips storage")
        case .key:
            return localized(
                "Разблокируйте Связку ключей для доступа к данным Clips", "Unlock Keychain to access Clips data")
        case .read: return localized("Не удалось прочитать данные Clips", "Couldn’t read Clips data")
        case .write: return localized("Не удалось записать данные в буфер обмена", "Couldn’t write to the clipboard")
        case .noText: return localized("В этой записи нет текста", "This item has no plain text")
        case .noSelection: return localized("Выберите запись", "Select an item")
        case .changed: return localized("Буфер обмена изменился", "The clipboard changed")
        case .tooLarge: return localized("Превышен допустимый размер данных", "The data exceeds the size limit")
        case .format:
            return localized("Выберите файл XML с шаблонами Clips или Clipy", "Choose a Clips or Clipy XML file")
        case .duplicate: return localized("Это сочетание уже используется", "This shortcut is already in use")
        case .expression:
            return localized(
                "Проверьте подстановки и наличие текста для шаблона", "Check the placeholders and available text")
        case .permission:
            return localized("Автовставка недоступна. Нажмите ⌘V", "Automatic paste unavailable. Press ⌘V.")
        case .missing: return localized("Запись больше недоступна", "Item is no longer available")
        case .target:
            return localized(
                "Вставка отменена при смене активного приложения", "The active application changed before paste")
        case .tooBusy: return localized("Очередь заполнена, запись пропущена", "Item skipped because the queue is full")
        case .shortcut:
            return localized(
                "Сочетание занято другой программой или системой", "Another app or macOS is using that shortcut")
        case .privacy:
            return localized("Содержимое защищено настройками приватности", "Protected by privacy preferences")
        case .invalidUpdate:
            return localized("Не удалось проверить обновление Clips", "Couldn’t check for Clips updates")
        }
    }
}

enum Kind: String, CaseIterable, Codable {
    case text, rtf, rtfd, html, url, files, image, pdf
    var name: String {
        switch self {
        case .text: return localized("Текст", "Text")
        case .rtf: return "RTF"
        case .rtfd: return "RTFD"
        case .html: return "HTML"
        case .url: return localized("Ссылка", "Link")
        case .files: return localized("Файлы", "Files")
        case .image: return localized("Изображение", "Image")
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
        case .plain: return localized("Вставить без форматирования", "Paste as plain text")
        case .remove: return localized("Удалить из истории", "Delete from history")
        case .pasteRemove: return localized("Вставить и удалить", "Paste and delete")
        }
    }
}
enum KeyMod: String, Codable, CaseIterable {
    case none, command, option, control, shift
    var name: String {
        switch self {
        case .none: return localized("Отключено", "Off")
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
            ("main", localized("Главное меню", "Main menu")), ("history", localized("История", "History")),
            ("snippets", localized("Шаблоны", "Snippets")), ("edit", localized("Редактор шаблонов", "Edit snippets")),
            ("settings", localized("Настройки", "Settings")), ("clear", localized("Очистить историю", "Clear history")),
            ("pause", localized("Пауза и продолжение", "Pause and resume")), ("search", localized("Поиск", "Search")),
            ("nextPaste", localized("Следующая запись из очереди", "Next queued item")),
        ]
    }
}

struct Preferences: Codable, Equatable {
    var maxItems = 30
    var maxSize = 128
    var itemSize = 16
    var sort = Position.used
    var duplicates = DuplicateRule.update
    var clearOnQuit = false
    var clearEvery = 0
    var automatic = true
    var rememberSnippets = false
    var confirmClear = true
    var clearMenu = true
    var icon = BarStyle.normal
    var theme = Theme.system
    var language = Language.automatic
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
    var titleLength = 42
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
            for f in group.sorted(by: { $0.type < $1.type }) {
                let key = Data(f.type.utf8)
                addLength(key.count)
                hash.update(data: key)
                addLength(f.bytes.count)
                hash.update(data: f.bytes)
            }
        }
        return Data(hash.finalize())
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
    static func normalize(_ text: String) -> Data {
        Data(text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).utf8)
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

    /// Partition only bulk indexing. Each worker returns independent values in the original order.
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
    var thumbnail: Data?
    var recognized: String?
    var copiedAt: Date?
    // Kept in encrypted metadata. Pinning never changes the history ranks used by templates.
    var pinnedAt: Date?
    var isPinned: Bool { !hidden && pinnedAt != nil }
    // A repeat may reuse the row ID. A pending removal applies only to the copy that was seen.
    var copyID: UUID?
    var captureID: UUID { copyID ?? id }
    var supportsUndo: Bool { !hidden && footprint <= 16 * mebibyte }
    var imageRevision: Data?
    var imageItems: [Int]?
    var scannedImages: Int?
    var objectCount: Int?
    var offersPlain: Bool?
    var address: String?
    var indexedText: String?
    var groupKinds: [Kind]?
    private(set) var searchIndex: Data?
    private var firstLine: String?
    private(set) var shortTitle: String?
    var supportsPlain: Bool { offersPlain ?? [.text, .rtf, .url].contains(kind) }
    var searchBody: String {
        [title, indexedText, address, recognized, source].compactMap { $0 }.joined(separator: "\n")
    }
    var typeLabel: String {
        if hidden { return label }
        guard let count = objectCount, count > 1 else { return kind.name }
        return "\(count) " + (groupKinds ?? [kind]).map(\.name).joined(separator: ", ")
    }

    mutating func indexPayload(_ payload: Payload) {
        guard !hidden else { return }
        let info = payload.indexDetails
        title = info.title
        offersPlain = info.plain
        objectCount = payload.items.count
        address = info.address
        indexedText = info.other
        groupKinds = info.kinds
        let images = Media.candidates(payload)
        imageItems = images.isEmpty ? nil : images
    }
    private enum CodingKeys: String, CodingKey {
        case id, created, lastUse, date, digest, size, title, kind, hidden, source, thumbnail, recognized
        case copiedAt, pinnedAt, copyID, imageRevision, imageItems, scannedImages, objectCount, offersPlain, address,
            indexedText,
            groupKinds
    }

    mutating func prepareSearch() {
        guard !hidden else {
            searchIndex = nil
            return
        }
        searchIndex = SearchWords.normalize(searchBody)
        firstLine = Self.line(title)
        shortTitle = firstLine?.shortened(160)
    }
    private static func line(_ value: String) -> String? {
        let line = value.drop(while: \.isWhitespace).prefix { !$0.isNewline }
        return line.isEmpty ? nil : String(line)
    }
    var label: String {
        if hidden { return localized("Конфиденциальная запись", "Confidential item") }
        if let firstLine { return firstLine }
        if searchIndex != nil { return kind.name }
        return Self.line(title) ?? kind.name
    }
    var icon: String { hidden ? "lock" : kind.symbol }
    func matches(_ words: SearchWords) -> Bool {
        guard !words.parts.isEmpty else { return true }
        guard !hidden else { return false }
        let body =
            searchIndex ?? SearchWords.normalize(searchBody)
        return words.parts.allSatisfy {
            !$0.folded.isEmpty && (body.range(of: $0.folded) != nil || kind.name.localizedStandardContains($0.text))
        }
    }
}
struct Snippet: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var text = ""
    var enabled = true
    var macros = false
}
struct Folder: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var enabled = true
    var shortcut: KeyChord?
    var snippets: [Snippet] = []
    var displayName: String {
        guard name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return name }
        let fallback = localized("Без названия", "Untitled")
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
        return String(prefix(limit))
    }
}
