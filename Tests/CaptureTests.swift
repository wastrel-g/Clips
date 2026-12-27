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
    let gaps: [(Int?, Int)] = [
        (nil, 10), (0, 10), (31, 10), (32, 17), (61, 17), (62, 31), (109, 31),
        (110, 45), (179, 45), (180, 50), (549, 50), (550, 10), (2000, 10),
    ]
    for (gap, expected) in gaps {
        try expect(
            Session.followUpInterval(after: gap.map { Double($0) / 1000 }) == Double(expected) / 1000,
            "bounded follow-up interval for each observed cadence")
    }
    try cadence(nil)
    s.startTimers()
    try cadence(10, 0)
    try spinUntil({ s.pollInterval == 0.075 }, seconds: 2)
    try cadence(75, 0)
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
    try cadence(75, 0)
    s.prefs.economicalPolling = true
    s.reducePollingIfIdle(at: ProcessInfo.processInfo.systemUptime + 20)
    try cadence(75, 0)
    s.reducePollingIfIdle(at: .greatestFiniteMagnitude)
    s.startTimers()
    try cadence(500, 50)
    let version = board.changeCount
    s.anticipateCopy()
    try cadence(75, 0)
    try expect(board.changeCount == version && s.history.isEmpty, "a hint never reads old contents as a new copy")
    s.reducePollingIfIdle(at: ProcessInfo.processInfo.systemUptime + 2)
    try cadence(500, 50)
    s.poll(force: true)
    try cadence(75, 0)
    s.reducePollingIfIdle(at: .greatestFiniteMagnitude)
    s.togglePause()
    s.anticipateCopy()
    try cadence(nil)
    s.reducePollingIfIdle(at: .greatestFiniteMagnitude)
    try cadence(nil)
    s.togglePause()
    try cadence(10, 0)
    s.reducePollingIfIdle(at: .greatestFiniteMagnitude)
    s.prefs.economicalPolling = nil
    try cadence(75, 0)
    s.prefs.economicalPolling = true
    s.reducePollingIfIdle(at: .greatestFiniteMagnitude)
    try writer.write(Payload(text: "repeat"), to: board)
    let deadline = Date().addingTimeInterval(2)
    while s.pollInterval == 0.5 && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    try cadence(10, 0)
    try drain(s)
    while s.pollInterval == 0.010 && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    try cadence(75, 0)
    try expect(s.history.map(\.title) == ["repeat"], "first version after idle recorded just once")
    s.reducePollingIfIdle(at: .greatestFiniteMagnitude)
    s.beginCollection()
    s.anticipateCopy()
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
    try cadence(75, 0)
    s.reducePollingIfIdle(at: .greatestFiniteMagnitude)
    try cadence(500, 50)
    s.cancelQueue()
    s.beginCollection()
    s.cancelQueue()
    try cadence(75, 0)
    s.beginCollection()
    s.togglePause()
    try cadence(nil)
    s.togglePause()
    try cadence(10, 0)
    s.beginCollection()
    s.suspend(Notification(name: NSWorkspace.willSleepNotification))
    try writer.write(Payload(text: "asleep"), to: board)
    try cadence(nil)
    s.resume(Notification(name: NSWorkspace.didWakeNotification))
    try cadence(10, 0)
    s.poll(force: true)
    try drain(s)
    try spinUntil({ s.pollInterval == 0.075 }, seconds: 2)
    try cadence(75, 0)
    try expect(s.pasteQueue == nil && s.history.map(\.title) == ["repeat"], "wake discards stale pasteboard")
    s.beginCollection()
    for _ in 0...256 {
        try writer.write(Payload(text: "same"), to: board)
        s.poll()
    }
    try expect(s.pasteQueue?.total == 256 && s.pasteQueue?.collecting == false, "full queue stops without a gap")
    try expect(s.message == Issue.tooBusy.errorDescription, "overflow is visible")
    try cadence(75, 0)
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
    try checkChangingDeclarations()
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

// Simulate an owner that publishes a second type as the first one is
// requested. Adding a representation does not increment changeCount.
private final class LateRepresentation: NSObject, NSPasteboardItemDataProvider {
    let type: BoardType
    let data: Data
    private(set) var added = false

    init(_ type: BoardType, _ data: Data) {
        self.type = type
        self.data = data
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType requested: BoardType) {
        added = pasteboard?.setData(data, forType: type) == true
        item.setString("sample", forType: requested)
    }
}

@MainActor
private func checkChangingDeclarations() throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let prefs = Preferences()
    let html = Data("<b>sample</b>".utf8)
    for type in [BoardType.secret, .html] {
        var watcher = BoardMonitor(board)
        let prior = watcher.count
        let item = NSPasteboardItem()
        let provider = LateRepresentation(type, type == .secret ? Data() : html)
        try expect(item.setDataProvider(provider, forTypes: [.string]), "test provider")
        let version = board.clearContents()
        try expect(board.writeObjects([item]), "publish initial declaration")
        let early = try watcher.sample(board, active: nil, prefs: prefs)
        try expect(provider.added && board.changeCount == version, "same owner adds a representation during read")
        try expect(early == nil && watcher.count == prior && watcher.needsQuickRetry, "discard incomplete sample")
        let settled = try watcher.sample(board, active: nil, prefs: prefs)
        try expect(watcher.count == version && !watcher.needsQuickRetry, "one retry resolves the same owner")
        if type == .secret {
            try expect(settled == nil, "late privacy marker excludes the whole copy")
        } else {
            try expect(
                settled?.items == [
                    [Flavor(BoardType.string.rawValue, Data("sample".utf8)), Flavor(type.rawValue, html)]
                ],
                "retry captures both representations in order")
        }
    }
}

@MainActor
private func replacementBoard(_ token: UUID) -> NSPasteboard {
    NSPasteboard(name: .init("dev.wstrl.Clips.tests.replacement." + token.uuidString))
}

@MainActor
func replaceTestCopy(_ token: UUID) throws {
    let b = replacementBoard(token)
    let objects = try unwrap(b.pasteboardItems)
    try expect(objects.count == 10, "another process receives all ten items")
    for (i, item) in objects.enumerated() {
        let types = item.types.filter { $0.rawValue != "public.utf16-external-plain-text" }
        try expect(
            types == [.string, .secret, .remote, .origin]
                && item.data(forType: .string) == Data("Поле \(i) 🎨".utf8)
                && item.data(forType: .secret) == Data() && item.data(forType: .remote) == Data()
                && item.data(forType: .origin) == Data("example.source".utf8),
            "exact contents, order and privacy markers of item \(i)")
    }
    b.clearContents()
    try expect(b.setString("replacement", forType: .string), "external writer takes ownership")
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
        defaults.itemSize == 64 && defaults.maxSize == 128 && restored.itemSize == 16,
        "new per-item budget is independent of stored limits")
    var writer = BoardMonitor(board)
    var upgraded = defaults
    upgraded.itemSize = 32
    for count in [16 * mebibyte, 17 * mebibyte, 32 * mebibyte, 33 * mebibyte, 64 * mebibyte, 64 * mebibyte + 1] {
        try autoreleasepool {
            let bytes = Data(repeating: 65, count: count)
            let source = Payload([[Flavor(BoardType.string.rawValue, bytes)]], source: "example.synthetic")
            try writer.write(source, to: board)
            let version = board.changeCount
            for settings in [restored, upgraded, defaults] {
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
    let text = Flavor(BoardType.string.rawValue, Data("one".utf8))
    let html = Flavor(BoardType.html.rawValue, Data("<p>one</p>".utf8))
    let rtf = Flavor(BoardType.rtf.rawValue, Data("{\\rtf1 one}".utf8))
    for group in [[text], [text, html, rtf], [text, rtf, html]] {
        let body = Payload([group], source: "com.example.source")
        try writer.write(body, to: board, expected: board.changeCount, localOnly: true)
        let item = try unwrap(board.pasteboardItems?.first)
        let declared = group.map { BoardType($0.type) } + [.origin]
        try expect(
            item.types.filter(declared.contains) == declared && item.string(forType: .origin) == body.source
                && group.allSatisfy { item.data(forType: BoardType($0.type)) == $0.bytes },
            "root write preserves byte order, original representations and source")
        let stale = writer.count
        board.clearContents()
        try expect(board.setString("other", forType: .string), "intervening copy")
        try mustFail("stale root write") { try writer.write(body, to: board, expected: stale) }
        try expect(
            board.string(forType: .string) == "other" && board.data(forType: .origin) == nil,
            "never attach a marker to a newer copy")
    }

    let large = Flavor(BoardType.string.rawValue, Data(repeating: 97, count: mebibyte))
    let mixed = Payload([[large], [text, html]])
    try writer.write(mixed, to: board)
    var tiny = defaults
    tiny.itemSize = 1
    try mustFail("total includes every item and representation") {
        _ = try BoardMonitor.read(board, expected: board.changeCount, active: nil, previous: nil, prefs: tiny)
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
    let token = UUID()
    let shared = replacementBoard(token)
    defer { shared.releaseGlobally() }
    var peer = BoardMonitor(shared)
    try peer.write(privateCopy, to: shared)
    let owned = peer.count
    let other = Process()
    other.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    other.arguments = ["--replace-test-copy", token.uuidString]
    try other.run()
    defer { if other.isRunning { other.terminate() } }
    try spinUntil({ !other.isRunning }, seconds: 15)
    try expect(other.terminationStatus == 0, "external reader checked every item's markers and bytes")
    try mustFail("external change cancels pending paste") {
        try peer.write(Payload(text: "stale"), to: shared, expected: owned)
    }
    let replacement = try peer.sample(shared, active: nil, prefs: defaults)
    try expect(
        replacement == Payload(text: "replacement") && shared.data(forType: .origin) == nil,
        "external replacement remains untouched and visible to monitoring")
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
