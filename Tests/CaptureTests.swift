import AppKit
import CryptoKit

@MainActor
func checkCaptureModes() throws {
    let board = NSPasteboard.withUniqueName()
    let s = try Session(
        library: Library(Vault(key: SymmetricKey(size: .bits256))), board: board, defaults: nil, demo: true)
    var writer = BoardMonitor(board)
    func cadence(_ ms: Int?, _ tolerance: Int? = nil, line: Int = #line) throws {
        try expect(s.pollInterval == ms.map { Double($0) / 1000 }, "one capture interval", line: line)
        try expect(s.pollTolerance == tolerance.map { Double($0) / 1000 }, "capture tolerance", line: line)
    }
    try cadence(nil)
    s.startTimers()
    try cadence(75, 12)
    s.beginCollection()
    s.startTimers()
    try cadence(25, 4)
    for i in 0..<2 {
        try writer.write(Payload(text: "repeat"), to: board)
        s.poll()
        s.poll(force: true)
        try expect(s.pasteQueue?.total == i + 1, "one snapshot per pasteboard version")
    }
    s.finishCollection()
    try cadence(75, 12)
    s.cancelQueue()
    s.beginCollection()
    s.cancelQueue()
    try cadence(75, 12)
    s.beginCollection()
    s.togglePause()
    try cadence(nil)
    s.togglePause()
    try cadence(75, 12)
    s.beginCollection()
    s.suspend(Notification(name: NSWorkspace.willSleepNotification))
    try writer.write(Payload(text: "asleep"), to: board)
    try cadence(nil)
    s.resume(Notification(name: NSWorkspace.didWakeNotification))
    s.poll(force: true)
    try drain(s)
    try cadence(75, 12)
    try expect(s.pasteQueue == nil && s.history.map(\.title) == ["repeat"], "wake discards stale pasteboard")
    s.beginCollection()
    for _ in 0...256 {
        try writer.write(Payload(text: "same"), to: board)
        s.poll()
    }
    try expect(s.pasteQueue?.total == 256 && s.pasteQueue?.collecting == false, "full queue stops without a gap")
    try expect(s.message == Issue.tooBusy.errorDescription, "overflow is visible")
    try cadence(75, 12)
    s.cancelQueue()
    s.beginCollection()
    try cadence(25, 4)
    try s.finish()
    try cadence(nil)
}

@MainActor
func checkMixedObjects() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let bitmap = try unwrap(
        NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 3,
            hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let pixels = try unwrap(bitmap.bitmapData)
    pixels.initialize(repeating: 255, count: bitmap.bytesPerRow * 2)
    let jpeg = try unwrap(bitmap.representation(using: .jpeg, properties: [:]))
    let cases: [[[BoardType]]] = [
        [[.string], [.string]], [[.string, .rtf], [.string, .rtf]], [[.string], [.string, .rtf]],
        [[.string], [.string], [.string, .html]], [[.string], [.string, .URL]], [[.string, .rtf, .html]],
        [[.jpeg]], [[.rtf]], [[.html]],
    ]
    for groups in cases {
        let objects = groups.enumerated().map { index, types in
            types.map { type in
                let value = "Item \(index)"
                let data: Data
                switch type {
                case .rtf: data = Data("{\\rtf1\\ansi \(value)}".utf8)
                case .html: data = Data("<p>\(value)</p>".utf8)
                case .URL: data = Data("https://example.org/\(index)".utf8)
                case .jpeg: data = jpeg
                default: data = Data(value.utf8)
                }
                return Flavor(type.rawValue, data)
            }
        }
        let original = Payload(objects)
        var writer = BoardMonitor(board)
        try writer.write(original, to: board)
        let result = try unwrap(
            BoardMonitor.read(
                board, expected: board.changeCount, active: nil, previous: nil,
                prefs: Preferences()))
        let types = result.items.map { $0.map { $0.type } }
        // The root pasteboard can also offer plain text synthesized from the sole
        // rich item. Verify it refers to that item. Never allow additions to a group.
        if groups == [[.rtf]] || groups == [[.html]] {
            let item = try unwrap(result.items.first)
            try expect(
                result.items.count == 1 && item.filter { $0.type != BoardType.string.rawValue } == objects[0],
                "single rich original preserved")
            for text in item where text.type == BoardType.string.rawValue {
                try expect(
                    String(decoding: text.bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        == "Item 0",
                    "AppKit plain fallback refers to the same object")
            }
        } else {
            try expect(
                result.items == objects,
                "representations remain associated with their original object \(groups) → \(types)")
        }
        try writer.write(result, to: board)
        try expect(board.pasteboardItems?.count == groups.count, "round trip preserves every pasteboard item")
    }
}
