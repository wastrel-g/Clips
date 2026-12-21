import AppKit

struct WebLink: Sendable {
    let source: String
    let url: URL

    init?(_ raw: String) {
        guard raw.utf8.count <= 8192, !raw.contains("\\"),
            raw.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
            let link = URLComponents(string: raw), ["https", "http"].contains(link.scheme?.lowercased() ?? ""),
            let host = link.host, !host.isEmpty, !host.contains("%"), link.user == nil, link.password == nil,
            link.port.map({ (1...65535).contains($0) }) != false,
            let url = link.url, url.host != nil, let decoded = raw.removingPercentEncoding,
            decoded.rangeOfCharacter(from: .controlCharacters) == nil,
            host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
        else { return nil }
        source = raw
        self.url = url
    }

    /// Keep original octets in every retained component. Even URLComponents.queryItems
    /// would rewrite some escapes. Decline to touch access-bearing or ambiguous URLs.
    func cleaned() -> (String, Int)? {
        let end = source.firstIndex(of: "#") ?? source.endIndex
        guard let query = source[..<end].firstIndex(of: "?") else { return nil }
        let base = String(source[..<query])
        let tail = String(source[end...])
        let tracking: Set<String> = [
            "fbclid", "gclid", "dclid", "msclkid", "yclid", "gbraid", "wbraid", "mc_cid", "mc_eid",
        ]
        let credentials = [
            "signature", "signed", "token", "hmac", "auth", "oauth", "session", "expires", "password", "secret",
            "nonce",
            "credential", "access", "apikey", "keyid", "policy", "xamz", "xgoog", "ticket", "invite", "redirect",
            "checksum",
            "security", "jwt", "digest", "verify", "reset", "secure", "onetime", "downloadkey",
            "login", "signin", "activation", "magiclink", "redeem", "bearer", "recovery", "saml", "challenge",
            "confirmation", "callback", "privatekey", "secretkey", "clientid", "invalidate", "unsubscribe",
        ]
        func protected(_ raw: String) -> Bool {
            let key = raw.lowercased().filter { $0.isLetter || $0.isNumber }
            return [
                "sig", "key", "code", "s", "k", "hash", "state", "otp", "exp", "pin", "pass", "pwd", "sso", "mac",
                "sas", "se", "sp", "sv", "sk", "url", "target", "next", "return", "payload", "data", "encrypted",
                "validate", "recover", "confirm", "cnonce", "sessionid", "opaque", "activate",
            ].contains(key)
                || credentials.contains { key.contains($0) }
        }
        func opaque(_ value: String) -> Bool {
            value.count > 96 || value.contains("://") || value.contains("=") || value.contains("%")
                || value.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" && $0 != "-" }).contains {
                    $0.count >= 24
                        || ($0.count >= 12 && $0.contains(where: \.isNumber) && $0.contains(where: \.isLetter))
                }
        }
        let path = url.path.removingPercentEncoding ?? url.path
        guard !path.contains(";"), !path.contains("?") else { return nil }
        guard !path.split(separator: "/").contains(where: { protected(String($0)) || opaque(String($0)) }),
            let fragment = tail.removingPercentEncoding, !protected(fragment), !opaque(fragment)
        else { return nil }
        let raw = source[source.index(after: query)..<end]
        guard !raw.contains(";"), !raw.contains("?") else { return nil }
        var keep = [Substring]()
        var changed = 0
        for parameter in raw.split(separator: "&", omittingEmptySubsequences: false) {
            let pair = parameter.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, let key = pair[0].removingPercentEncoding?.lowercased(), !key.isEmpty,
                key.utf8.count <= 80, key.allSatisfy({ $0.isLetter || $0.isNumber || "_-.".contains($0) }),
                !protected(key), let decoded = pair[1].removingPercentEncoding
            else { return nil }
            if key.hasPrefix("utm_") || tracking.contains(key) {
                changed += 1
            } else {
                guard !opaque(decoded), !decoded.contains("&"), !decoded.contains(";") else { return nil }
                keep.append(parameter)
            }
        }
        guard changed > 0 else { return nil }
        return (base + (keep.isEmpty ? "" : "?" + keep.joined(separator: "&")) + tail, changed)
    }
}

enum TextLayout: String, CaseIterable, Sendable {
    case ru = "RU"
    case en = "EN"
    case uk = "UK"
    enum Keyboard: String, CaseIterable, Sendable {
        case mac = "Mac"
        case pc = "PC"
        case windows = "Windows"
    }

    // Same physical keys on ABC, ЙЦУКЕН and the Ukrainian layouts. On
    // Apple's Ukrainian layout И and І swap positions compared with PC.
    func letters(_ keyboard: Keyboard) -> String {
        switch self {
        case .en: return "qwertyuiop[]asdfghjkl;'zxcvbnm,."
        case .ru: return "йцукенгшщзхъфывапролджэячсмитьбю"
        case .uk: return keyboard == .mac ? "йцукенгшщзхїфивапролджєячсмітьбю" : "йцукенгшщзхїфівапролджєячсмитьбю"
        }
    }

    private func keys(_ keyboard: Keyboard) -> String {
        let lower = letters(keyboard)
        if self == .en { return lower + "QWERTYUIOP{}ASDFGHJKL:\"ZXCVBNM<>/?\u{60}~\\|@#$%^&*" }
        let base = lower + lower.uppercased()
        switch (self, keyboard) {
        case (.ru, .mac): return base + "/?][ёЁ\"№%:,.;"
        case (.uk, .mac): return base + "/?'~ґҐ\"№%:,.;"
        case (.uk, .pc): return base + ".,ґҐʼ₴\"№;%:?*"
        case (.uk, .windows): return base + ".,'₴ґҐ\"№;%:?*"
        default: return base + ".,ёЁ\\/\"№;%:?*"
        }
    }

    private func table(to other: Self, keyboard: Keyboard) -> [Character: Character] {
        var result = Dictionary(uniqueKeysWithValues: zip(keys(keyboard), other.keys(keyboard)))
        // Some Russian PC keyboard tables emit Latin Ë for Shift + Ё.
        if self == .ru, keyboard == .pc { result["Ë"] = result["Ё"] }
        return result
    }

    // Show a keyboard selector only for a real ambiguity. Compare the
    // keys present, without materializing another full converted string.
    func options(_ text: String, to other: Self) -> [Keyboard] {
        var seen = [[Character: Character]]()
        return Keyboard.allCases.filter { keyboard in
            let map = table(to: other, keyboard: keyboard)
            for prior in seen {
                let changed = Set(map.keys).union(prior.keys).filter { (map[$0] ?? $0) != (prior[$0] ?? $0) }
                if changed.isEmpty || text.rangeOfCharacter(from: CharacterSet(charactersIn: String(changed))) == nil {
                    return false
                }
            }
            seen.append(map)
            return true
        }
    }

    func convert(_ text: String, to other: Self, keyboard: Keyboard = .windows) -> String {
        let map = table(to: other, keyboard: keyboard)
        var value = ""
        value.reserveCapacity(text.utf8.count)
        for character in text { value.append(map[character] ?? character) }
        return value
    }
}

/// The six built-ins operate on a literal string, never on a parsed template.
enum Cleanup: CaseIterable {
    case phone, amount, invisible, quotes, csv, html
    var title: String {
        switch self {
        case .phone: return tr("clean.phone")
        case .amount: return tr("clean.amount")
        case .invisible: return tr("clean.invisible")
        case .quotes: return tr("clean.quotes")
        case .csv: return tr("clean.csv")
        case .html: return tr("clean.html")
        }
    }
    func apply(_ value: String) -> String {
        let s = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch self {
        case .phone: return s.filter { !" \u{a0}\u{202f}()-–‑".contains($0) }
        case .amount: return s.filter { !" \u{a0}\u{202f}₽".contains($0) }.replacingOccurrences(of: "−", with: "-")
        case .invisible: return s.filter { $0 != "\u{ad}" && $0 != "\u{200b}" }
        case .quotes: return String(value.map { "«»“„”".contains($0) ? "\"" : ("‘’".contains($0) ? "'" : $0) })
        case .csv: return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        case .html:
            return value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
    }
}

enum TextChange: String, CaseIterable {
    case trim, spaces, wrap, uppercase, lowercase, camelcase, snakecase, kebabcase
    var title: String {
        switch self {
        case .trim: return tr("text.trim")
        case .spaces: return tr("text.spaces")
        case .wrap: return tr("text.wrap")
        case .uppercase: return tr("text.upper")
        case .lowercase: return tr("text.lower")
        case .camelcase: return "camelCase"
        case .snakecase: return "snake_case"
        case .kebabcase: return "kebab-case"
        }
    }
    func apply(_ text: String) throws -> String {
        guard text.utf8.count <= 8 * mebibyte else { throw Issue.tooLarge }
        switch self {
        case .spaces:
            return text.replacingOccurrences(of: #"[ \u00A0\u202F]{2,}"#, with: " ", options: .regularExpression)
        case .wrap:
            // Merge only adjacent prose lines. Leave paragraphs, indentation,
            // punctuation-led lines, addresses, lists and apparent code alone.
            var result = ""
            var line = ""
            var newline: Character?
            var prose = false
            func append() {
                let plain =
                    line.first?.isLetter == true && !line.contains(where: { "{}<>:/@=\t;[]()".contains($0) })
                    && (!line.contains(".")
                        || line.range(of: #"[\p{L}\d]\.[\p{L}\d]"#, options: .regularExpression) == nil)
                if let newline {
                    if prose && plain && line.first?.isLowercase == true && result.last?.isLetter == true {
                        result.append(" ")
                    } else {
                        result.append(newline)
                    }
                }
                result += line
                line = ""
                prose = plain
            }
            for c in text {
                if c.isNewline {
                    append()
                    newline = c
                } else {
                    line.append(c)
                }
            }
            append()
            return result
        default: return try Template().transform(text, with: rawValue)
        }
    }
}

enum ColorStyle: String, CaseIterable {
    case hex = "HEX"
    case rgb = "RGB"
    case hsl = "HSL"
    func converted(_ text: String, prefs: Preferences) throws -> String {
        guard let color = Swatch.parse(text, prefs: prefs)?.usingColorSpace(.sRGB) else { throw Issue.format }
        let r = color.redComponent
        let g = color.greenComponent
        let b = color.blueComponent
        let a = color.alphaComponent
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicit =
            a != 1 || input.contains("/") || input.count(where: { $0 == "," }) == 3
            || (!input.contains("(") && [4, 8].contains(input.filter { $0 != "#" }.count)
                && input.filter { $0 != "#" }.allSatisfy(\.isHexDigit))
        func fmt(_ v: CGFloat) -> String {
            String(format: "%.7g", locale: Locale(identifier: "en_US_POSIX"), Double(v))
        }
        let alpha = explicit ? " / " + fmt(a) : ""
        switch self {
        case .hex:
            return "#"
                + ([r, g, b] + (explicit ? [a] : [])).map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
        case .rgb:
            return "rgb(" + [r, g, b].map { fmt($0 * 255) }.joined(separator: " ") + alpha + ")"
        case .hsl:
            let high = max(r, g, b)
            let low = min(r, g, b)
            let diff = high - low
            let l = (high + low) / 2
            let s = diff == 0 ? 0 : diff / (1 - abs(2 * l - 1))
            var h: CGFloat = 0
            if diff > 0 {
                if high == r {
                    h = (g - b) / diff
                } else if high == g {
                    h = (b - r) / diff + 2
                } else {
                    h = (r - g) / diff + 4
                }
            }
            return "hsl(\(fmt((h+6).truncatingRemainder(dividingBy:6)*60)) \(fmt(s*100))% \(fmt(l*100))%\(alpha))"
        }
    }
}
