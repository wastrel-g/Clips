import Foundation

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
    struct Plan {
        struct Token {
            let full: Range<String.Index>
            let parts: [String]
        }
        let input: String
        var tokens = [Token]()
        var warning: String?
        var problemRange: NSRange?
        var needsClipboard: Bool { tokens.contains { $0.parts.first == "clipboard" } }
        init(_ text: String) throws {
            input = text
            guard text.utf8.count <= mebibyte else { throw Issue.tooLarge }
            var start = text.startIndex
            while let open = text.range(of: "{{", range: start..<text.endIndex) {
                guard tokens.count < 1024 else { throw Issue.tooLarge }
                let window = text[open.upperBound...].prefix(514)
                guard let close = window.range(of: "}}"), close.lowerBound > open.upperBound,
                    !text[open.upperBound..<close.lowerBound].contains(where: { $0 == "{" || $0 == "}" || $0.isNewline }
                    )
                else {
                    warn(
                        open.lowerBound..<window.endIndex,
                        localized("Закройте подстановку двумя скобками }}", "Close the placeholder with }}"))
                    break
                }
                let span = open.lowerBound..<close.upperBound
                start = span.upperBound
                let parts = text[open.upperBound..<close.lowerBound].split(
                    separator: "|", omittingEmptySubsequences: false
                ).map { $0.trimmingCharacters(in: .whitespaces) }
                let key = parts[0]
                if !["clipboard", "cursor", "timestamp", "uuid"].contains(key), !key.hasPrefix("random:"),
                    !key.hasPrefix("history:"),
                    key.range(of: Template.datePattern, options: .regularExpression) == nil
                {
                    warn(span, localized("Неизвестная подстановка", "Unknown placeholder"))
                }
                for filter in parts.dropFirst()
                where !Template.filters.contains(filter.lowercased()) && !filter.hasPrefix("replace:") {
                    warn(span, localized("Неизвестное преобразование", "Unknown filter"))
                }
                tokens.append(Token(full: span, parts: parts))
            }
        }
        private mutating func warn(_ range: Range<String.Index>, _ reason: String) {
            guard warning == nil else { return }
            let line = input[..<range.lowerBound].reduce(1) { $0 + ($1.isNewline ? 1 : 0) }
            warning = localized("Строка \(line). ", "Line \(line). ") + reason
            problemRange = NSRange(range, in: input)
        }
    }
    private static let datePattern = #"^(datetime|date|time|weekday)(?:([+-][0-9]{1,4})([dmhwMy]))?(?::(.{1,128}))?$"#
    func render(_ input: String) throws -> Expansion { try render(Plan(input)) }
    func render(_ plan: Plan) throws -> Expansion {
        let input = plan.input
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
        for token in plan.tokens {
            let full = token.full
            output.text += input[last..<full.lowerBound]
            last = full.upperBound
            let parts = token.parts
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
        let rx = try NSRegularExpression(pattern: Self.datePattern)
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
