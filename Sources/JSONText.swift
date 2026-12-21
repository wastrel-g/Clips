import Foundation

/// JSON grammar with a whitespace-only writer. Keys, strings and number tokens
/// are never decoded into a dictionary, NSNumber, Double or normalized text.
struct JSONText {
    enum Mode { case check, pretty, compact }
    private let bytes: [UInt8]
    private let mode: Mode
    private var output = [UInt8]()
    private var i = 0
    private let limit: Int
    private var current: UInt8 { i < bytes.count ? bytes[i] : 0 }
    private var decimal: Bool { (48...57).contains(current) }

    static func transform(_ input: String, mode: Mode, limit: Int = 32 * mebibyte) throws -> String {
        guard input.utf8.count <= limit else { throw Issue.tooLarge }
        var scanner = JSONText(bytes: Array(input.utf8), mode: mode, limit: limit)
        try scanner.value(depth: 0)
        scanner.space()
        guard scanner.i == scanner.bytes.count else { throw scanner.parseError }
        return mode == .check ? input : String(decoding: scanner.output, as: UTF8.self)
    }

    private var parseError: Issue {
        let start = bytes.prefix(i)
        let line = start.count(where: { $0 == 10 }) + 1
        let column =
            String(decoding: start.suffix(from: start.lastIndex(of: 10).map { $0 + 1 } ?? 0), as: UTF8.self).count + 1
        return Issue.xml(tr("json.error", line, column))
    }
    private mutating func space() {
        while current == 32 || current == 10 || current == 9 || current == 13 { i += 1 }
    }
    private mutating func copy(_ start: Int) throws {
        if mode == .check { return }
        guard output.count + (i - start) <= limit else { throw Issue.tooLarge }
        output.append(contentsOf: bytes[start..<i])
    }
    private mutating func indent(_ depth: Int) throws {
        guard mode == .pretty else { return }
        guard output.count + depth * 2 + 1 <= limit else { throw Issue.tooLarge }
        output.append(10)
        output.append(contentsOf: repeatElement(UInt8(32), count: depth * 2))
    }
    private mutating func symbol(_ c: UInt8) throws {
        guard current == c else { throw parseError }
        i += 1
        try copy(i - 1)
    }
    private mutating func unit() throws -> UInt16 {
        var n: UInt16 = 0
        for _ in 0..<4 {
            n *= 16
            switch current {
            case 48...57: n += UInt16(current - 48)
            case 65...70: n += UInt16(current - 55)
            case 97...102: n += UInt16(current - 87)
            default: throw parseError
            }
            i += 1
        }
        return n
    }
    private mutating func string() throws {
        guard current == 34 else { throw parseError }
        let start = i
        i += 1
        while current != 34 {
            if i & 0x3fff == 0 { try Task.checkCancellation() }
            guard current >= 32 else { throw parseError }
            if current != 92 {
                i += 1
                continue
            }
            i += 1
            switch current {
            case 34, 47, 92, 98, 102, 110, 114, 116: i += 1
            case 117:
                i += 1
                let scalar = try unit()
                if (0xd800...0xdbff).contains(scalar) {
                    guard current == 92, i + 1 < bytes.count, bytes[i + 1] == 117 else { throw parseError }
                    i += 2
                    guard (0xdc00...0xdfff).contains(try unit()) else { throw parseError }
                } else if (0xdc00...0xdfff).contains(scalar) {
                    throw parseError
                }
            default: throw parseError
            }
        }
        i += 1
        try copy(start)
    }
    private mutating func digits() throws {
        guard decimal else { throw parseError }
        repeat { i += 1 } while decimal
    }
    private mutating func number() throws {
        let start = i
        if current == 45 { i += 1 }
        if current == 48 { i += 1 } else { try digits() }
        if current == 46 {
            i += 1
            try digits()
        }
        if current == 101 || current == 69 {
            i += 1
            if current == 43 || current == 45 { i += 1 }
            try digits()
        }
        try copy(start)
    }
    private mutating func value(depth: Int) throws {
        guard depth <= 128 else { throw Issue.tooLarge }
        try Task.checkCancellation()
        space()
        switch current {
        case 34: try string()
        case 45, 48...57: try number()
        case 116, 102, 110:
            let literal = current == 116 ? "true" : (current == 102 ? "false" : "null")
            for c in literal.utf8 { try symbol(c) }
        case 91, 123:
            let object = current == 123
            let end: UInt8 = object ? 125 : 93
            try symbol(current)
            space()
            if current != end {
                while true {
                    try indent(depth + 1)
                    if object {
                        try string()
                        space()
                        try symbol(58)
                        if mode == .pretty { output.append(32) }
                    }
                    try value(depth: depth + 1)
                    space()
                    if current != 44 { break }
                    try symbol(44)
                    space()
                }
                try indent(depth)
            }
            try symbol(end)
        default: throw parseError
        }
    }
}
