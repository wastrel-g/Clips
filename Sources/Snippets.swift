import Foundation

#if canImport(FoundationXML)
    import FoundationXML
#endif

enum SnippetXML {
    static let maxBytes = 16 * mebibyte
    static func encode(_ folders: [Folder]) throws -> Data {
        func escape(_ value: String) -> String {
            value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\r", with: "&#13;")
        }
        var result = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<folders>\n"
        for folder in folders {
            let key = folder.shortcut.map { " code=\"\($0.code)\" modifiers=\"\($0.flags)\"" } ?? ""
            result += "  <folder enabled=\"\(folder.enabled)\"\(key)><title>\(escape(folder.name))</title><snippets>\n"
            for item in folder.snippets {
                result +=
                    "    <snippet enabled=\"\(item.enabled)\" macros=\"\(item.macros)\"><title>\(escape(item.name))</title><content>\(escape(item.text))</content></snippet>\n"
            }
            result += "  </snippets></folder>\n"
        }
        result += "</folders>\n"
        let data = Data(result.utf8)
        guard data.count <= maxBytes else { throw Issue.tooLarge }
        let decoded = try decode(data)
        guard decoded.count == folders.count else { throw Issue.format }
        return data
    }

    static func decode(_ data: Data) throws -> [Folder] {
        guard data.count <= maxBytes else { throw Issue.tooLarge }
        guard let source = String(data: data, encoding: .utf8), !source.contains("\0"),
            source.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil,
            source.range(of: "<!ENTITY", options: .caseInsensitive) == nil,
            let doc = try? XMLDocument(
                xmlString: source, options: [.nodeLoadExternalEntitiesNever, .nodePreserveWhitespace]),
            let root = doc.rootElement(), root.name == "folders"
        else { throw Issue.format }
        var count = 0
        func value(_ e: XMLElement, _ name: String) throws -> String {
            guard let node = e.elements(forName: name).first else { throw Issue.format }
            return node.stringValue ?? ""
        }
        func flag(_ e: XMLElement, _ name: String, fallback: Bool) -> Bool {
            e.attribute(forName: name)?.stringValue.flatMap(Bool.init) ?? fallback
        }
        let folders = try root.elements(forName: "folder").map { elem in
            var f = Folder(name: try value(elem, "title"), enabled: flag(elem, "enabled", fallback: true))
            if let c = elem.attribute(forName: "code")?.stringValue.flatMap(UInt32.init),
                let flags = elem.attribute(forName: "modifiers")?.stringValue.flatMap(UInt32.init),
                c < 128, flags & (KeyChord.cmd | KeyChord.opt | KeyChord.ctrl) != 0,
                flags & ~(KeyChord.cmd | KeyChord.opt | KeyChord.ctrl | KeyChord.shift) == 0
            {
                f.shortcut = KeyChord(code: c, flags: flags)
            }
            guard let items = elem.elements(forName: "snippets").first else { throw Issue.format }
            f.snippets = try items.elements(forName: "snippet").map { child in
                count += 1
                guard count <= 10000 else { throw Issue.tooLarge }
                let text = try value(child, "content")
                guard text.utf8.count <= mebibyte else { throw Issue.tooLarge }
                return Snippet(
                    name: try value(child, "title"), text: text,
                    enabled: flag(child, "enabled", fallback: true), macros: flag(child, "macros", fallback: false))
            }
            return f
        }
        guard folders.count <= 1000 else { throw Issue.tooLarge }
        if folders.isEmpty && (root.children ?? []).contains(where: { $0.kind == .element }) { throw Issue.format }
        return folders
    }
}

struct Expansion: Equatable {
    var text = ""
    var cursor: Int?
    var derived = false
}

/// Expansion never evaluates imported code or recursively interprets pasted text.
struct Template {
    var now = Date()
    var locale = Locale.current
    var zone = TimeZone.current
    var clipboard: () throws -> String = { throw Issue.expression }
    var history: (Int) throws -> String = { _ in throw Issue.expression }

    static let examples = [
        "clipboard", "history:1", "history:1..3", "cursor", "date", "date:dd.MM.yyyy",
        "date+1d", "date:endOfMonth", "time", "datetime", "weekday", "timestamp", "random:1..100", "random:A,B,C",
        "uuid",
    ]
    static let filters = [
        "trim", "replace:foo:bar", "length", "uppercase", "lowercase", "camelcase", "snakecase", "kebabcase",
        "fullwidth", "halfwidth", "urlencode", "urldecode", "base64", "json",
    ]
    func render(_ input: String) throws -> Expansion {
        guard input.utf8.count <= mebibyte else { throw Issue.tooLarge }
        let regex = try NSRegularExpression(pattern: #"\{\{([^{}\n]{1,512})\}\}"#)
        let matches = regex.matches(in: input, range: NSRange(input.startIndex..., in: input))
        guard matches.count <= 1024 else { throw Issue.tooLarge }
        var output = Expansion()
        var last = input.startIndex
        var context = [Int: String]()
        func resolve(_ index: Int) throws -> String {
            if let existing = context[index] { return existing }
            let value = try index == 0 ? clipboard() : history(index)
            guard !value.isEmpty, value.utf8.count <= mebibyte else { throw Issue.expression }
            context[index] = value
            output.derived = true
            return value
        }
        for match in matches {
            guard let full = Range(match.range, in: input), let token = Range(match.range(at: 1), in: input) else {
                throw Issue.expression
            }
            output.text += input[last..<full.lowerBound]
            last = full.upperBound
            let parts = input[token].split(separator: "|", omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            let key = parts[0]
            var value: String
            if key == "cursor" {
                guard parts.count == 1, output.cursor == nil else { throw Issue.expression }
                output.cursor = output.text.utf16.count
                continue
            } else if key == "clipboard" {
                value = try resolve(0)
            } else if key.hasPrefix("history:") {
                let range = key.dropFirst(8).components(separatedBy: "..")
                guard (1...2).contains(range.count), let first = Int(range[0]), let end = Int(range.last ?? ""),
                    first >= 1, end <= 1000, first <= end
                else { throw Issue.expression }
                value = ""
                for i in first...end {
                    if i != first { value += "\n" }
                    value += try resolve(i)
                    guard value.utf8.count <= mebibyte else { throw Issue.tooLarge }
                }
            } else if key == "timestamp" {
                value = String(Int(now.timeIntervalSince1970))
            } else if key == "uuid" {
                value = UUID().uuidString
            } else if key.hasPrefix("random:") {
                let args = String(key.dropFirst(7))
                let range = args.components(separatedBy: "..")
                if range.count == 2, let a = Int(range[0]), let b = Int(range[1]), a <= b {
                    value = String(Int.random(in: a...b))
                } else if let choice = args.split(separator: ",").randomElement(), !args.contains("..") {
                    value = choice.trimmingCharacters(in: .whitespaces)
                } else {
                    throw Issue.expression
                }
            } else if let date = try formatted(key) {
                value = date
            } else {
                output.text += input[full]
                continue
            }
            for filter in parts.dropFirst() {
                value = try transform(value, with: filter)
                guard value.utf8.count <= mebibyte else { throw Issue.tooLarge }
            }
            output.text += value
            guard output.text.utf8.count <= mebibyte else { throw Issue.tooLarge }
        }
        output.text += input[last...]
        guard !output.text.isEmpty, output.text.utf8.count <= mebibyte else { throw Issue.expression }
        return output
    }

    private func formatted(_ key: String) throws -> String? {
        let pattern = #"^(datetime|date|time|weekday)(?:([+-][0-9]{1,4})([dmhwMy]))?(?::(.{1,128}))?$"#
        let rx = try NSRegularExpression(pattern: pattern)
        guard let match = rx.firstMatch(in: key, range: NSRange(key.startIndex..., in: key)) else { return nil }
        func part(_ i: Int) -> String? { Range(match.range(at: i), in: key).map { String(key[$0]) } }
        let units: [String: Calendar.Component] = [
            "d": .day, "m": .minute, "h": .hour, "w": .weekOfYear, "M": .month, "y": .year,
        ]
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        var date = now
        if let n = part(2).flatMap(Int.init), let unit = units[part(3) ?? ""] {
            guard let adjusted = cal.date(byAdding: unit, value: n, to: date) else { throw Issue.expression }
            date = adjusted
        }
        var format = part(4) ?? ""
        if format == "endOfMonth" || format.hasPrefix("endOfMonth:") {
            guard let end = cal.dateInterval(of: .month, for: date)?.end,
                let final = cal.date(byAdding: .day, value: -1, to: end)
            else { throw Issue.expression }
            format = String(format.dropFirst(11))
            date = final
        }
        let df = DateFormatter()
        df.locale = locale
        df.calendar = cal
        df.timeZone = zone
        if !format.isEmpty {
            df.dateFormat = format
        } else {
            switch part(1) {
            case "time": df.timeStyle = .short
            case "weekday": df.dateFormat = "EEEE"
            case "datetime":
                df.dateStyle = .medium
                df.timeStyle = .short
            default: df.dateStyle = .medium
            }
        }
        return df.string(from: date)
    }

    private func transform(_ input: String, with name: String) throws -> String {
        switch name.lowercased() {
        case "uppercase": return input.uppercased()
        case "lowercase": return input.lowercased()
        case "trim": return input.trimmingCharacters(in: .whitespacesAndNewlines)
        case "length": return String(input.count)
        case "fullwidth", "halfwidth":
            return input.applyingTransform(.fullwidthToHalfwidth, reverse: name.lowercased() == "fullwidth") ?? input
        case "urlencode":
            let valid = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            guard let value = input.addingPercentEncoding(withAllowedCharacters: valid) else { throw Issue.expression }
            return value
        case "urldecode":
            guard let value = input.removingPercentEncoding else { throw Issue.expression }
            return value
        case "base64": return Data(input.utf8).base64EncodedString()
        case "json": return String(decoding: try JSONEncoder().encode(input), as: UTF8.self)
        case "snakecase", "kebabcase", "camelcase":
            let split = input.replacingOccurrences(
                of: #"([\p{Ll}\d])(\p{Lu})"#, with: "$1 $2", options: .regularExpression)
            let words = split.split { !($0.isLetter || $0.isNumber) }.map { $0.lowercased() }
            if name.lowercased() == "camelcase" {
                return words.enumerated().map {
                    $0.offset == 0 ? $0.element : $0.element.prefix(1).uppercased() + $0.element.dropFirst()
                }.joined()
            }
            return words.joined(separator: name.lowercased() == "kebabcase" ? "-" : "_")
        default:
            let args = name.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard args.count == 3, args[0] == "replace", !args[1].isEmpty else { throw Issue.expression }
            var value = ""
            var start = input.startIndex
            while let range = input.range(of: args[1], options: .literal, range: start..<input.endIndex) {
                value += input[start..<range.lowerBound]
                value += args[2]
                guard value.utf8.count <= mebibyte else { throw Issue.tooLarge }
                start = range.upperBound
            }
            value += input[start...]
            return value
        }
    }
}
