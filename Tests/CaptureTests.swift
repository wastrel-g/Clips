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
    let idle = try unwrap(s.maintenanceDate)
    try expect(idle.timeIntervalSinceNow > 365 * 86400, "no housekeeping heartbeat without scheduled work")
    s.prefs.clearEvery = 3600
    let cleanup = try unwrap(s.maintenanceDate)
    try expect((3595...3601).contains(cleanup.timeIntervalSinceNow), "schedule at actual cleanup deadline")
    NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
    try expect(s.maintenanceDate == cleanup, "clock notification keeps the original deadline")
    s.prefs.clearEvery = 0
    try expect(s.maintenanceDate == idle, "removing a deadline parks the timer")
    s.reducePollingIfIdle(at: .greatestFiniteMagnitude)
    try cadence(75, 12)
    s.prefs.economicalPolling = true
    s.reducePollingIfIdle(at: ProcessInfo.processInfo.systemUptime + 20)
    try cadence(75, 12)
    s.reducePollingIfIdle(at: .greatestFiniteMagnitude)
    s.startTimers()
    try cadence(500, 50)
    s.poll(force: true)
    try cadence(75, 12)
    s.reducePollingIfIdle(at: .greatestFiniteMagnitude)
    s.togglePause()
    try cadence(nil)
    s.reducePollingIfIdle(at: .greatestFiniteMagnitude)
    try cadence(nil)
    s.togglePause()
    try cadence(75, 12)
    s.reducePollingIfIdle(at: .greatestFiniteMagnitude)
    s.prefs.economicalPolling = nil
    try cadence(75, 12)
    s.prefs.economicalPolling = true
    s.reducePollingIfIdle(at: .greatestFiniteMagnitude)
    try writer.write(Payload(text: "repeat"), to: board)
    let deadline = Date().addingTimeInterval(2)
    while s.pollInterval == 0.5 && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    try cadence(75, 12)
    try drain(s)
    try expect(s.history.map(\.title) == ["repeat"], "first version after idle recorded just once")
    s.reducePollingIfIdle(at: .greatestFiniteMagnitude)
    s.beginCollection()
    s.reducePollingIfIdle(at: .greatestFiniteMagnitude)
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
    s.reducePollingIfIdle(at: .greatestFiniteMagnitude)
    try cadence(500, 50)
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
    try expect(s.maintenanceDate == nil, "no maintenance timer after shutdown")
}

@MainActor
func checkMixedObjects() throws {
    try checkCaptureLimits()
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

@MainActor
private func checkCaptureLimits() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let defaults = Preferences()
    var previous = defaults
    previous.itemSize = 16
    let restored = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(previous))
    try expect(
        defaults.itemSize == 32 && defaults.maxSize == 128 && restored.itemSize == 16,
        "new per-item budget is independent of stored limits")
    var writer = BoardMonitor(board)
    for count in [16 * mebibyte, 17 * mebibyte, 32 * mebibyte, 32 * mebibyte + 1] {
        try autoreleasepool {
            let bytes = Data(repeating: 65, count: count)
            let source = Payload([[Flavor(BoardType.string.rawValue, bytes)]], source: "example.synthetic")
            try writer.write(source, to: board)
            let version = board.changeCount
            for settings in [restored, defaults] {
                do {
                    let copy = try unwrap(
                        BoardMonitor.read(
                            board, expected: version, active: nil, previous: nil,
                            prefs: settings))
                    try expect(
                        copy == source && count <= settings.itemSize * mebibyte, "exact bytes at the configured limit")
                } catch Issue.size(let size, let limit) {
                    try expect(
                        size == count && limit == settings.itemSize * mebibyte && size > limit,
                        "every representation counts toward the byte budget")
                }
                try expect(board.changeCount == version, "no change on refusal")
            }
        }
    }

    let entries = (0..<10).map { [Flavor(BoardType.string.rawValue, Data("Поле \($0) 🎨".utf8))] }
    let privateCopy = Payload(entries, source: "example.source", concealed: true, remote: true)
    try writer.write(privateCopy, to: board)
    let objects = try unwrap(board.pasteboardItems)
    try expect(
        objects.count == 10
            && objects.allSatisfy {
                $0.types.contains(.remote) && $0.types.contains(.secret)
                    && $0.string(forType: .origin) == "example.source"
            }, "source and privacy markers on every object")
    let v = board.changeCount
    try expect(
        try BoardMonitor.read(board, expected: v, active: nil, previous: nil, prefs: defaults) == nil,
        "reject concealed copy")
    previous.protect = false
    try expect(
        try BoardMonitor.read(board, expected: v, active: nil, previous: nil, prefs: previous) == privateCopy,
        "ten independent UTF-8 items with origin survive a round trip")
    try mustFail("incomplete group rejected before clearing") {
        try writer.write(Payload([entries[0], []]), to: board, expected: v)
    }
    try expect(board.changeCount == v, "failed preparation preserves prior contents")
    var b = Payload(text: "visible")
    b.source = "allowed.app"
    var blocked = Payload(text: "restricted")
    blocked.source = "com.apple.Passwords"
    let combined = try b.objects() + blocked.objects()
    board.clearContents()
    try expect(board.writeObjects(combined), "two different source markers")
    try expect(
        try BoardMonitor.read(board, expected: board.changeCount, active: nil, previous: nil, prefs: defaults) == nil,
        "exclude the entire group if a later item has a blocked source")
}
