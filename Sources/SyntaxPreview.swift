import AppKit

enum SyntaxPreview {
    enum Language { case json, html, python, swift, javascript }
    struct Token: Sendable {
        enum Kind { case keyword, string, number, comment, tag }
        let kind: Kind
        let range: NSRange
    }

    static func language(_ text: String) -> Language? {
        let start = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if start.hasPrefix("{") || start.hasPrefix("[") {
            if (try? JSONText.transform(start, mode: .check, limit: 128 * 1024)) != nil { return .json }
        }
        let sample = String(start.prefix(4096))
        func matches(_ pattern: String) -> Bool { sample.range(of: pattern, options: .regularExpression) != nil }
        if sample.hasPrefix("<"),
            matches(#"(?i)^<(?:!doctype\s+html|html\b|[a-z][a-z0-9-]*\b[^>]{0,512}>[\s\S]*</[a-z])"#)
        {
            return .html
        }
        if matches(
            #"(?m)^\s*(?:(?:async\s+)?def\s+\w+\s*\(|(?:from\s+\w+\s+)?import\s+(?:os|sys|re|json|math|typing)\b|class\s+\w+[^:\n]*:|if __name__\s*==)"#
        ) {
            return .python
        }
        if matches(
            #"(?m)^\s*(?:import\s+(?:AppKit|Foundation|SwiftUI|UIKit)|(?:public\s+|private\s+|static\s+)?(?:func\s+\w+\s*\(|struct\s+\w+\s*[:{])|(?:var|let)\s+\w+\s*:\s*(String|Int|Bool))"#
        ) {
            return .swift
        }
        if matches(
            #"(?m)^\s*(?:export\s+)?(?:(?:async\s+)?function\s+\w+\s*\(|(?:const|let|var)\s+[\w$]+\s*=[^\n]*(?:=>|;)|console\.log\()"#
        ) {
            return .javascript
        }
        return nil
    }

    static func tokens(_ text: String) throws -> [Token] {
        try Task.checkCancellation()
        // Avoid partial UTF-8/UTF-16 ranges, and never color a truncated token.
        guard text.utf8.count <= 128 * 1024, let lang = language(text) else { return [] }
        let comments: String
        let keywords: String
        switch lang {
        case .html:
            comments = #"<!--.*?-->"#
            keywords = "doctype"
        case .json:
            comments = "(?!)"
            keywords = "true|false|null"
        case .python:
            comments = "#[^\\r\\n]*"
            keywords =
                "def|class|async|await|from|import|if|elif|else|for|in|while|return|True|False|None|try|except|with|as|yield|pass"
        case .swift:
            comments = #"//[^\r\n]*"#
            keywords =
                "struct|enum|let|var|class|import|func|private|public|return|static|case|switch|if|else|guard|throw|throws|try|nil|true|false|async|await|for|in|extension|protocol"
        case .javascript:
            comments = #"//[^\r\n]*"#
            keywords =
                "function|const|let|var|async|await|return|if|else|for|in|of|import|export|default|class|true|false|null|new|throw|try|catch"
        }
        let tag = lang == .html ? #"</?[A-Za-z][\w:-]*|/?>"# : "(?!)"
        let pattern =
            "(" + comments + ")"
            + #"|("(?:[^"\\\n\r]++|\\.)*"|'(?:[^'\\\n\r]++|\\.)*')|(\b(?:\#(keywords))\b)|(-?\b[0-9]+(?:\.[0-9]+)?\b)|(\#(tag))"#
        let regex = try NSRegularExpression(pattern: pattern)
        let styles: [Token.Kind] = [.comment, .string, .keyword, .number, .tag]
        var result = [Token]()
        regex.enumerateMatches(in: text, range: NSRange(location: 0, length: text.utf16.count)) { match, _, stop in
            guard let match, !Task.isCancelled, result.count < 2500 else {
                stop.pointee = true
                return
            }
            if let i = styles.indices.first(where: { match.range(at: $0 + 1).location != NSNotFound }) {
                result.append(Token(kind: styles[i], range: match.range))
            }
        }
        try Task.checkCancellation()
        return result
    }

    @MainActor static func paint(_ spans: [Token], in view: NSTextView) {
        guard let layout = view.layoutManager else { return }
        let length = view.string.utf16.count
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: length))
        for span in spans where NSMaxRange(span.range) <= length {
            let color: NSColor
            switch span.kind {
            case .keyword: color = .systemPurple
            case .string: color = .systemRed
            case .comment: color = .secondaryLabelColor
            case .number: color = .systemBlue
            case .tag: color = .systemTeal
            }
            layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: span.range)
        }
    }
}
