import AppKit
import CryptoKit

@MainActor
func checkCycleAndRules() throws {
    let board = NSPasteboard.withUniqueName()
    let l = try Library(Vault(key: SymmetricKey(size: .bits256)))
    let p = Preferences()
    let a = try unwrap(l.insert(Payload(text: "A"), prefs: p))
    let b = try unwrap(l.insert(Payload(text: "B"), prefs: p))
    let c = try unwrap(l.insert(Payload(text: "C"), prefs: p))
    try l.setPinned(true, captureID: a, prefs: p)
    let s = try Session(library: l, board: board, defaults: nil, demo: true)
    let panel = SearchPanel(s)
    let chord = KeyChord(code: 9, flags: KeyChord.ctrl | KeyChord.opt)
    try expect(KeyChord.actions.contains { $0.0 == "cycle" } && p.shortcuts["cycle"] == nil, "cycle opt-in")
    try expect(
        !KeyChord(code: 8, flags: KeyChord.cmd).validForRegistration
            && !KeyChord(code: 9, flags: KeyChord.cmd).validForRegistration, "never steal copy or paste")
    let before = board.changeCount
    panel.cyclePress(chord)
    try expect(panel.cycling && panel.selectedItem == .history(c), "newest comes first, independent of pins")
    panel.cyclePress(chord, repeatKey: true)
    try expect(panel.selectedItem == .history(c), "held key suppressed")
    panel.cyclePress(chord)
    panel.cycleFlags(.control)
    try expect(board.changeCount == before && panel.selectedItem == .history(b), "wait for release")
    panel.cycleFlags([])
    panel.cycleFlags([])
    try drain(s)
    try expect(board.string(forType: .string) == "B" && !panel.visible, "exactly one manual write on release")
    var count = board.changeCount
    for _ in 0..<4 { panel.cyclePress(chord) }
    try expect(panel.selectedItem == .history(c), "cycle wraps by copy date")
    try expect(try panel.route(stroke(53)), "Esc handles cycle")
    panel.cycleFlags([])
    panel.cyclePress(chord)
    s.demoDestination = "changed"
    panel.cycleFlags([])
    try drain(s)
    try expect(board.changeCount == count && !panel.visible, "cancel on Esc or focus change")
    panel.cyclePress(chord)
    var writer = BoardMonitor(board)
    try writer.write(Payload(text: "external"), to: board)
    count = board.changeCount
    panel.cycleFlags([])
    try expect(!panel.cycling, "cancel on board change")
    panel.cyclePress(chord)
    s.delete(c)
    try drain(s)
    panel.cycleFlags([])
    try expect(board.changeCount == count && !panel.visible, "cancel after deletion")
    panel.cyclePress(chord)
    s.suspend(Notification(name: NSWorkspace.willSleepNotification))
    panel.cycleFlags([])
    s.resume(Notification(name: NSWorkspace.didWakeNotification))
    s.beginCollection()
    panel.cyclePress(chord)
    try expect(!panel.cycling && board.changeCount == count, "lock and queue suppress switching")
    s.cancelQueue()
    panel.open(.history)
    panel.cyclePress(chord)
    try expect(!panel.cycling && panel.visible, "cannot hijack active search")
    panel.hide()
    let plain = Flavor(BoardType.string.rawValue, Data("test".utf8))
    let rich = Flavor(BoardType.rtf.rawValue, Data("{\\rtf1\\ansi test}".utf8))
    let link = Flavor(BoardType.URL.rawValue, Data("https://example.org/".utf8))
    let markup = Flavor(BoardType.html.rawValue, Data("<code>test</code>".utf8))
    let samples = [
        ("word", [[plain, rich], [plain, rich]]),
        ("browser", [[plain, markup, link]]),
        ("editor", [[plain, rich, markup]]),
        ("messenger", [[plain], [plain, markup]]),
    ]
    for (app, groups) in samples {
        let bundle = "test." + app
        s.demoDestination = bundle
        s.prefs.destinations = [bundle: PasteRule(name: app, style: .plain)]
        let original = Payload(groups, source: "test.source")
        s.add(original)
        try drain(s)
        let clip = try unwrap(s.history.first { $0.digest == original.fingerprint })
        s.select(.history(clip.id), pid: nil)
        try drain(s)
        try expect(
            board.string(forType: .string) == original.text && board.data(forType: .rtf) == nil
                && board.data(forType: .html) == nil, "plain policy for " + app)
        s.select(.history(clip.id), pid: nil, original: true)
        try drain(s)
        try expect(
            board.pasteboardItems?.count == groups.count
                && board.pasteboardItems?.first?.data(forType: BoardType(groups[0][1 < groups[0].count ? 1 : 0].type))
                    != nil,
            "original override " + app)
        s.prefs.destinations?[bundle]?.style = .original
        s.select(.history(clip.id), pid: nil, explicitAction: .plain)
        try drain(s)
        try expect(
            board.string(forType: .string) == original.text && board.data(forType: .rtf) == nil, "plain override")
        s.prefs.destinations?[bundle]?.style = .copy
        try expect(s.pastePlan(nil).manual && !s.pastePlan(nil, choice: .original).manual, "explicit before rule")
        s.prefs.destinations?[bundle]?.enabled = false
        try expect(s.pastePlan(nil).configured == .standard, "disable rule")
        s.prefs.destinations?.removeValue(forKey: bundle)
        try expect(!s.prefs.excludes("test.source") && s.pastePlan(nil).configured == .standard, "source independent")
    }
    s.prefs.thumbnails = false
    s.prefs.ocr = false
    s.demoDestination = "test.other"
    s.prefs.destinations = ["test.other": PasteRule(name: "Other", style: .plain)]
    s.add(Payload([[Flavor(BoardType.png.rawValue, Data([1, 2, 3]))]]))
    try drain(s)
    let binary = try unwrap(s.history.first { $0.kind == .image })
    count = board.changeCount
    s.select(.history(binary.id), pid: nil)
    try drain(s)
    try expect(
        s.message == Issue.noText.errorDescription && board.changeCount == count, "plain does not clobber on failure")
    try s.finish()
}
