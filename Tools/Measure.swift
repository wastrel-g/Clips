import AppKit
import CryptoKit
import os

// Release-only counters for expensive work. No copied values or user identifiers.
enum Counts {
    static let counters = OSAllocatedUnfairLock(initialState: [Int](repeating: 0, count: 4))
    static func tick(_ index: Int) { counters.withLock { $0[index] += 1 } }
    static var values: [Int] { counters.withLock { $0 } }
}

@main @MainActor
struct Measure {
    nonisolated static var now: Double { ProcessInfo.processInfo.systemUptime * 1000 }
    static func emit(_ name: String, _ series: [Double], _ unit: String = "ms") {
        print(Measurements(name, series, unit).row)
        fflush(stdout)
    }
    static func counter(_ name: String, _ value: Int) { emit(name, [Double(value)], "count") }
    static func series(_ name: String, _ n: Int = 21, run: (Int) throws -> Void) rethrows {
        var times = [Double]()
        for i in 0...n {
            try autoreleasepool {
                let t = now
                try run(i)
                if i > 0 { times.append(now - t) }
            }
        }
        emit(name, times)
    }
    static func run(_ interval: Double) {
        RunLoop.main.run(until: Date().addingTimeInterval(interval / 1000))
    }
    static func wait(_ limit: Double = 5000, until: () -> Bool) throws {
        let end = now + limit
        while !until() && now < end { run(0.25) }
        guard until() else { throw Issue.busy }
    }
    static func session(_ lib: Library? = nil) throws -> Session {
        let s = try Session(
            library: lib ?? Library(Vault(key: SymmetricKey(size: .bits256))),
            board: .withUniqueName(), defaults: nil, demo: true)
        s.prefs.automatic = false
        s.prefs.ocr = false
        return s
    }
    struct Usage {
        var info = rusage_info_v4()
        let start = Measure.now
        init() {
            let code = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
                }
            }
            precondition(code == 0)
        }
    }
    static func usage(_ name: String, _ start: Usage) {
        let final = Usage()
        let a = start.info
        let b = final.info
        let seconds = (final.start - start.start) / 1000
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let cpu =
            Double(b.ri_user_time + b.ri_system_time - a.ri_user_time - a.ri_system_time)
            * Double(info.numer) / Double(info.denom) / 1e9
        emit(name + ".time", [seconds], "s")
        emit(name + ".cpu", [100 * cpu / seconds], "%core")
        emit(name + ".wake", [Double(b.ri_interrupt_wkups - a.ri_interrupt_wkups) / seconds], "interrupt/s")
        emit(name + ".package", [Double(b.ri_pkg_idle_wkups - a.ri_pkg_idle_wkups) / seconds], "idle_wake/s")
        emit(name + ".energy", [Double(b.ri_billed_energy - a.ri_billed_energy)], "billed_raw")
        emit(name + ".phys", [Double(b.ri_phys_footprint) / Double(mebibyte)], "MiB")
        emit(name + ".rss", [Double(b.ri_resident_size) / Double(mebibyte)], "MiB")
        emit(name + ".peak", [Double(b.ri_lifetime_max_phys_footprint) / Double(mebibyte)], "MiB")
    }
    static func timers() throws {
        let s = try session()
        defer { try? s.finish() }
        s.startTimers()
        func phase(_ name: String, stopped: Bool = false) {
            let t = Usage()
            let count = Counts.values[0]
            run(2100)
            let steps = Counts.values[0] - count
            precondition(stopped ? steps == 0 : steps > 0)
            emit("poll." + name, [Double(steps) * 1000 / (now - t.start)], "calls/s")
            usage("poll." + name, t)
        }
        phase("idle")
        s.beginCollection()
        phase("collect")
        s.finishCollection()
        phase("finish")
        s.beginCollection()
        s.cancelQueue()
        phase("cancel")
        s.togglePause()
        phase("pause", stopped: true)
        s.togglePause()
        s.suspend(Notification(name: NSWorkspace.willSleepNotification))
        phase("sleep", stopped: true)
        s.board.clearContents()
        precondition(s.board.setString("skipped", forType: .string))
        s.resume(Notification(name: NSWorkspace.didWakeNotification))
        phase("wake")
        precondition(s.history.isEmpty)
    }
    static func capture(_ gap: Int, phase: Int, collecting: Bool, before: Bool = false) throws -> Int {
        let s = try session()
        defer { try? s.finish() }
        if before { s.beginCollection() }
        s.startTimers()
        if collecting && !before {
            run(80)
            s.beginCollection()
        }
        let start = now
        let n = gap == 600 ? 8 : 20
        var sent = 0
        let data = (0..<n).map { "value-\($0)" }
        var actual = [Double]()
        while now - start < Double(phase + gap * (n - 1) + 200) {
            if sent < n && now - start >= Double(phase + sent * gap) {
                s.board.clearContents()
                precondition(s.board.setString(data[sent], forType: .string))
                sent += 1
                actual.append(now - start)
            }
            run(1)
        }
        try wait { s.capturePending == 0 }
        if collecting { s.finishCollection() }
        let saved =
            collecting
            ? s.pasteQueue!.order.compactMap { s.pasteQueue!.snapshots[$0]?.text }
            : s.history.reversed().map(\.title)
        precondition(sent == n && saved.last == data.last)
        precondition(saved == data.filter { saved.contains($0) })
        let prefix = collecting ? (before ? "queue.initial" : "queue.running") : "history"
        let label = "\(prefix).\(gap).\(phase)"
        counter(label + ".received", saved.count)
        emit(label + ".intervals", zip(actual.dropFirst(), actual).map(-))
        if gap >= 120 { precondition(saved == data) }
        return saved.count
    }
    // Exercise both real timers and the real store. Advance only the
    // inactivity threshold so every phase starts at the same timer boundary.
    static func economy() throws {
        for saving in [false, true] {
            for pair in [false, true] {
                let phases = [15, 91, 179, 313, 362, 406, 433, 467]
                var success = 0
                var observed = [Double]()
                for phase in phases {
                    let s = try session()
                    defer { try? s.finish() }
                    s.prefs.economicalPolling = saving
                    s.startTimers()
                    run(12)
                    s.reducePollingIfIdle(at: .greatestFiniteMagnitude)
                    // Measure established cadence, after the bounded startup burst.
                    if !saving { try wait { s.pollInterval == 0.075 } }
                    precondition(s.pollInterval == (saving ? 0.5 : 0.075))
                    let start = now
                    var sent = 0
                    var count = s.board.changeCount
                    var first = 0.0
                    while now - start < Double(phase + 740) {
                        if sent < (pair ? 2 : 1) && now - start >= Double(phase + sent * 120) {
                            s.board.clearContents()
                            precondition(s.board.setString("test-\(sent)", forType: .string))
                            if sent == 0 { first = now }
                            sent += 1
                        }
                        if s.monitor.count != count {
                            count = s.monitor.count
                            if sent == 1 { observed.append(now - first) }
                        }
                        run(1)
                    }
                    try wait { s.capturePending == 0 }
                    let data = s.history.reversed().map(\.title)
                    if pair {
                        precondition(data == ["test-0", "test-1"] || data == ["test-1"])
                    } else {
                        precondition(data == ["test-0"])
                    }
                    if data.first == "test-0" { success += 1 }
                    precondition(s.pollInterval == 0.075)
                }
                let name = "idle.\(saving ? 500 : 75).\(pair ? "pair" : "one")"
                counter(name + ".first_of_eight", success)
                if !pair || !saving { precondition(success == phases.count) }
                if !pair { emit(name + ".detection", observed) }
            }
        }
    }

    static func longIdle() throws {
        let s = try session()
        defer { try? s.finish() }
        s.prefs.economicalPolling = true
        s.startTimers()
        let start = Usage()
        run(29_000)
        precondition(s.pollInterval == 0.075)
        usage("adaptive.active", start)
        run(2_000)
        precondition(s.pollInterval == 0.5)
        let slow = Usage()
        let checks = Counts.values[0]
        run(60_000)
        usage("adaptive.idle", slow)
        counter("adaptive.idle.checks", Counts.values[0] - checks)
        s.board.clearContents()
        precondition(s.board.setString("first after 90s", forType: .string))
        try wait { s.history.first?.title == "first after 90s" }
        precondition(s.pollInterval == 0.010)
        try wait { s.pollInterval == 0.075 }
    }

    static func writes(_ dir: URL, count: Int, group: Int) throws {
        let key = SymmetricKey(size: .bits256)
        let url = dir.appendingPathComponent("write-\(count)-\(group).sqlite")
        let partURL = dir.appendingPathComponent("part-\(count)-\(group).sqlite")
        var groups = [Folder]()
        for i in 0..<(count / group) {
            let entries = (0..<group).map {
                Snippet(name: "Item \($0)", text: "\(i) \($0) " + String(repeating: "x", count: 1024))
            }
            groups.append(Folder(name: "Group \(i)", snippets: entries))
        }
        let name = "snippets.\(count).\(group)"
        do {
            let lib = try Library(Vault(url: url, key: key))
            let part = try Vault(url: partURL, key: key)
            try lib.confirmLaunch()
            try lib.saveFolders(groups)
            try part.transaction {
                try part.put(groups.map(\.id), at: "order")
                for f in groups { try part.put(f, at: f.id.uuidString) }
            }
            var main = [Double]()
            var byFolder = [Double]()
            for i in 0...21 {
                let k = i % groups.count
                groups[k].snippets[i].text += "!"
                let changed = groups[k]
                for full in i.isMultiple(of: 2) ? [true, false] : [false, true] {
                    let t = now
                    if full { try lib.saveFolders(groups) } else { try part.put(changed, at: changed.id.uuidString) }
                    let elapsed = now - t
                    if i != 0 {
                        if full { main.append(elapsed) } else { byFolder.append(elapsed) }
                    }
                }
            }
            emit(name + ".save", main)
            emit(name + ".folder", byFolder)
        }
        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize!
        emit(name + ".disk", [Double(bytes)], "bytes")
        var opening = [Double]()
        for i in 0...21 {
            try autoreleasepool {
                let t = now
                let db = try Library(Vault(url: url, key: key))
                let contents = try db.takeInitialFolders()
                let elapsed = now - t
                precondition(!db.recovering && contents == groups)
                if i > 0 { opening.append(elapsed) }
            }
        }
        emit(name + ".open", opening)
        let reopened = try Library(Vault(url: url, key: key))
        let restored = try reopened.folders()
        let other = try Vault(url: partURL, key: key)
        let list = try other.get("order", as: [UUID].self)!
        let part = try list.map { try other.get($0.uuidString, as: Folder.self)! }
        precondition(restored == groups && part == groups)
        let s = try session(reopened)
        series(name + ".input") { i in
            var item = s.folders[0].snippets[i]
            item.text += "1"
            s.editSnippet(item, folder: 0, at: i)
        }
        try s.finish()
        for i in 0...21 { groups[0].snippets[i].text += "1" }
        let saved = try Library(Vault(url: url, key: key)).folders()
        precondition(saved == groups)
    }
    static func actions() throws {
        let initial = Usage()
        let p = Preferences()
        let vault = try Vault(key: SymmetricKey(size: .bits256))
        let l = try Library(vault)
        for i in 0..<30 { try l.insert(Payload(text: "test \(i)"), prefs: p) }
        try series("session.30.open") { _ in
            let client = try session(Library(vault))
            precondition(client.history.count == 30)
            try client.finish()
        }
        let s = try session(l)
        defer { try? s.finish() }
        let panel = SearchPanel(s)
        var open = [Double]()
        series("panel.30.open_close") { i in
            let start = now
            panel.open(.history)
            if i != 0 { open.append(now - start) }
            precondition(panel.count == 30 && panel.selection >= 0)
            panel.hide()
        }
        emit("panel.30.open", open)
        panel.open(.history)
        series("panel.30.query") { i in
            panel.searchFor("test \(10+i%10)")
            precondition(panel.count == 1)
        }
        panel.hide()
        try series("paste.30.private") { _ in
            let selected = s.history[2]
            s.select(.history(selected.id), pid: nil)
            try wait { !s.pendingPaste }
            precondition(s.board.string(forType: .string) == selected.title)
        }
        try wait { s.capturePending == 0 }
        s.add(Payload(text: String(repeating: "a", count: 20000) + "tailmatch"))
        try wait { s.capturePending == 0 }
        panel.open(.history)
        try series("panel.tail.first") { _ in
            s.extendedSearch.clear()
            panel.searchFor("tailmatch")
            try wait { panel.count == 1 && panel.selectedItem == .history(s.history[0].id) }
            precondition(s.extendedSearch.readCount == 1)
            panel.searchFor("")
        }
        s.extendedSearch.clear()
        let reads = s.extendedSearch.readCount
        try series("panel.tail.query") { _ in
            for query in ["tail", "tailma", "tailmatch"] { panel.searchFor(query) }
            try wait { panel.count == 1 && panel.selectedItem == .history(s.history[0].id) }
            panel.searchFor("")
        }
        panel.searchFor("tailmatch")
        try wait { panel.count == 1 && panel.selection >= 0 }
        counter("panel.tail.matches", panel.count)
        counter("panel.tail.reads", s.extendedSearch.readCount - reads)
        precondition(s.extendedSearch.readCount - reads == 1)
        precondition(s.extendedSearch.bytes <= 12 * mebibyte)
        panel.hide()
        usage("small", initial)
    }
    static func picture(_ seed: Int) -> Payload {
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 3840, pixelsHigh: 2160, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        let ctx = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 3840, height: 2160).fill()
        ("CLIPS TEST \(seed)" as NSString).draw(
            at: NSPoint(x: 240, y: 1000),
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 160), .foregroundColor: NSColor.black,
            ])
        NSGraphicsContext.restoreGraphicsState()
        let image = bitmap.representation(using: .png, properties: [:])!
        return Payload([[Flavor(BoardType.png.rawValue, image)]])
    }
    static func images() throws {
        let samples = (0..<6).map { i in autoreleasepool { picture(i) } }
        let warm = try session()
        warm.prefs.ocr = true
        warm.add(samples[0])
        try wait(90000) { warm.history.first?.recognized != nil }
        try warm.finish()
        for ocr in [false, true] {
            for same in [true, false] {
                let s = try session()
                s.prefs.ocr = ocr
                let name = "images.\(same ? "repeat":"new").\(ocr ? "ocr":"no_ocr")"
                let count = Counts.values
                let initial = Usage()
                var latencies = [Double]()
                for sample in samples {
                    let t = now
                    s.add(same ? samples[0] : sample)
                    try wait { s.capturePending == 0 }
                    latencies.append(now - t)
                }
                try wait(90000) {
                    s.media.pending == 0 && s.history.count == (same ? 1 : 6)
                        && s.history.allSatisfy { $0.thumbnail != nil && (!ocr || $0.recognized != nil) }
                }
                emit(name + ".visible", latencies)
                emit(name + ".complete", [now - initial.start])
                let delta = zip(Counts.values, count).map(-)
                for (i, key) in ["timer", "scaled", "vision", "thumbnail"].enumerated() where i > 0 {
                    counter(name + "." + key, delta[i])
                }
                let expected = same ? 1 : samples.count
                precondition(delta[3] == expected && delta[2] == (ocr ? expected : 0))
                // OCR and preview share the same oriented decode.
                precondition(delta[1] == expected)
                usage(name, initial)
                s.clearDerived()
                try wait { s.history.allSatisfy { $0.thumbnail == nil && $0.recognized == nil } }
                try s.finish()
            }
        }
    }
    // Use fixed spacing instead of checking for completion in a fast loop.
    // This lets both versions do the same work with no test observer polling.
    static func paced() throws {
        for wave in 0..<3 {
            for collecting in [wave == 1, wave != 1] {
                let s = try session()
                defer { try? s.finish() }
                s.startTimers()
                if collecting { s.beginCollection() }
                let mode = collecting ? "collect" : "history"
                let start = Usage()
                for n in 0..<80 {
                    autoreleasepool {
                        let prefix = "sample \(n) "
                        s.board.clearContents()
                        precondition(s.board.setString(prefix + String(repeating: "x", count: 10000), forType: .string))
                        run(250)
                        precondition(s.history.first?.title.hasPrefix(prefix) == true)
                        precondition(s.snapshot.rows(.history, matching: "sample").count == s.history.count)
                    }
                }
                usage("paced.\(mode).\(wave)", start)
                if collecting {
                    s.finishCollection()
                    precondition(s.pasteQueue?.total == 80)
                    s.cancelQueue()
                }
            }
        }
    }

    static func soak(_ seconds: Int) throws {
        let s = try session()
        defer { try? s.finish() }
        s.startTimers()
        let start = Usage()
        let cycles = 10
        var writes = 0
        for cycle in 0..<cycles {
            let beginning = Usage()
            let interval = Double(seconds * 1000) / Double(cycles)
            run(interval * 2 / 3)
            usage("idle.\(cycle)", beginning)
            let work = Usage()
            s.beginCollection()
            var index = 0
            while now - beginning.start < interval - 250 {
                try autoreleasepool {
                    let content = "sample \(cycle) \(index) " + String(repeating: "x", count: 10000)
                    s.board.clearContents()
                    precondition(s.board.setString(content, forType: .string))
                    try wait(3000) { s.history.first?.title.hasPrefix("sample \(cycle) \(index) ") == true }
                    precondition(s.snapshot.rows(.history, matching: "sample").count == s.history.count)
                    index += 1
                    writes += 1
                    if index.isMultiple(of: 100) {
                        s.finishCollection()
                        precondition(s.pasteQueue?.total == 100)
                        s.cancelQueue()
                        s.beginCollection()
                    }
                }
                run(220)
            }
            s.cancelQueue()
            precondition(s.history.count <= 30)
            run(max(0, interval - (now - beginning.start)))
            usage("active.\(cycle)", work)
            counter("active.\(cycle).writes", index)
        }
        usage("soak", start)
        counter("soak.writes", writes)
    }
    static func boot() throws {
        var times = [Double]()
        for i in 0...21 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            process.arguments = ["--ready"]
            let pipe = Pipe()
            process.standardOutput = pipe
            let t = now
            try process.run()
            let data = pipe.fileHandleForReading.readData(ofLength: 1)
            if i > 0 { times.append(now - t) }
            process.waitUntilExit()
            precondition(data == Data([1]) && process.terminationStatus == 0)
        }
        emit("launch.empty", times)
    }

    static func queue() throws {
        let s = try session()
        defer { try? s.finish() }
        s.startTimers()
        var writer = BoardMonitor(s.board)
        for _ in 0..<2 {
            s.beginCollection()
            precondition(s.pollInterval == 0.025)
            for i in 0..<20 {
                try writer.write(Payload(text: "\((i/2))"), to: s.board)
                s.poll()
                s.poll(force: true)
            }
            s.finishCollection()
            precondition(s.pollInterval == 0.075)
            guard let queue = s.pasteQueue else { throw Issue.missing }
            precondition(queue.order.compactMap { queue.snapshots[$0]?.text } == (0..<20).map { String($0 / 2) })
            s.cancelQueue()
        }
        try wait { s.capturePending == 0 }
        counter("queue.repeated", 40)
    }

    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ClipsBench-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        if CommandLine.arguments.last == "--ready" {
            let s = try session()
            FileHandle.standardOutput.write(Data([1]))
            try s.finish()
            return
        }
        print(Measurements.header)
        switch CommandLine.arguments.last {
        case "--soak": try soak(1800)
        case "--short": try soak(30)
        case "--paced": try paced()
        case "--idle": try longIdle()
        case "--capture":
            for (name, collecting, before) in [
                ("history", false, false), ("queue.running", true, false), ("queue.initial", true, true),
            ] {
                for gap in [40, 120, 600] {
                    var total = 0
                    for offset in [15, 91, 179, 313] {
                        total += try capture(gap, phase: offset, collecting: collecting, before: before)
                    }
                    counter("\(name).\(gap).total", total)
                }
            }
            try timers()
            try economy()
        case "--images": try images()
        case "--writes":
            for count in [100, 1000, 8000] { try writes(dir, count: count, group: 100) }
            try writes(dir, count: 8000, group: 8000)
        case "--boot": try boot()
        case "--actions":
            try actions()
            try queue()
        default: throw Issue.format
        }
    }
}
