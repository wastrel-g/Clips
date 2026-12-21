import Foundation
import os

enum Language: String, Codable, CaseIterable, Sendable {
    case automatic, ru, en, de, it, ja, uk, fa
    case ptBR = "pt-BR"
    case zhHans = "zh-Hans"

    static let supported = allCases.filter { $0 != .automatic }
    private static let state = OSAllocatedUnfairLock(initialState: Language.automatic)
    static var current: Language {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
    var name: String {
        switch self {
        case .automatic: return tr("language.system")
        case .ru: return "Русский"
        case .en: return "English"
        case .de: return "Deutsch"
        case .it: return "Italiano"
        case .ja: return "日本語"
        case .uk: return "Українська"
        case .fa: return "فارسی"
        case .ptBR: return "Português (Brasil)"
        case .zhHans: return "简体中文"
        }
    }
    static func resolve(_ languages: [String]) -> Language {
        for identifier in languages {
            let code = Locale.Language(identifier: identifier).languageCode?.identifier
            if code == "pt" { return .ptBR }
            if code == "zh" { return .zhHans }
            if let code, let match = Language(rawValue: code), match != .automatic { return match }
        }
        return .en
    }
    private static let system = resolve(Locale.preferredLanguages)
    static var resolved: Language {
        let language = current
        return language == .automatic ? system : language
    }
    static var rtl: Bool { resolved == .fa }
    static var locale: Locale {
        let language = resolved
        if current == .automatic, let id = Locale.preferredLanguages.first,
            Locale.Language(identifier: id).languageCode == Locale.Language(identifier: language.rawValue).languageCode,
            language != .ptBR && language != .zhHans
        {
            return Locale(identifier: id)
        }
        return Locale(identifier: language.rawValue)
    }

    // Only signed bundle resources are used in apps. Command-line tests have a
    // sibling Resources directory, independent of the working directory.
    private static let loaded = OSAllocatedUnfairLock(initialState: [Language: [String: String]]())
    fileprivate static func catalog(_ language: Language) -> [String: String]? {
        // Load just the interface being displayed. Holding every translation
        // in a menu-bar process costs memory even when all windows are closed.
        loaded.withLock { tables in
            if let cached = tables[language] { return cached }
            let bundle = Bundle.main
            let root =
                bundle.bundleURL.pathExtension == "app"
                ? bundle.resourceURL
                : bundle.executableURL?.deletingLastPathComponent().appendingPathComponent("Resources")
            guard let url = root?.appendingPathComponent(language.rawValue + ".lproj/Localizable.strings"),
                let data = try? Data(contentsOf: url),
                let strings = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String]
            else { return nil }
            tables[language] = strings
            return strings
        }
    }
    static var catalogs: [Language: [String: String]] {
        Dictionary(
            uniqueKeysWithValues: supported.compactMap { language in
                catalog(language).map { (language, $0) }
            })
    }

    func plural(_ n: Int) -> String {
        switch self {
        case .ru, .uk:
            if n % 10 == 1 && n % 100 != 11 { return "one" }
            if (2...4).contains(n % 10) && !(12...14).contains(n % 100) { return "few" }
            return "many"
        case .ja, .zhHans: return "other"
        case .ptBR, .fa: return n <= 1 ? "one" : "other"
        default: return n == 1 ? "one" : "other"
        }
    }
}

/// Expand indexed parameters in a single pass so user content cannot become a format string.
func tr(_ key: String, _ values: Any...) -> String {
    let language = Language.resolved
    let table = Language.catalog(language)
    let template = table?[key] ?? Language.catalog(.en)?[key] ?? key
    guard !values.isEmpty else { return template }
    var result = ""
    var tail = template[...]
    while let open = tail.firstIndex(of: "{"), let end = tail[open...].firstIndex(of: "}"),
        let index = Int(tail[tail.index(after: open)..<end]), values.indices.contains(index)
    {
        result += tail[..<open]
        if let n = values[index] as? Int {
            result +=
                language != .fa && (0..<1000).contains(n) ? String(n) : n.formatted(.number.locale(Language.locale))
        } else {
            let argument = String(describing: values[index])
            result += language == .fa ? "\u{2068}" + argument + "\u{2069}" : argument
        }
        tail = tail[tail.index(after: end)...]
    }
    return result + tail
}

func formatBytes(_ value: Int) -> String {
    tr("bytes." + Language.resolved.plural(value), value)
}
