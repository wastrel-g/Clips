import AppKit
import CryptoKit

enum Failure: Error { case expected(String) }
var checks = 0
func expect(_ condition: @autoclosure () throws -> Bool, _ why: String, line: Int = #line) throws {
    guard try condition() else { throw Failure.expected("\(line) \(why)") }
    checks += 1
}
func mustFail(_ name: String, _ block: () throws -> Void) throws {
    do { try block() } catch {
        checks += 1
        return
    }
    throw Failure.expected(name)
}
func unwrap<T>(_ value: T?, line: Int = #line) throws -> T {
    guard let value else { throw Failure.expected("Unexpected nil at \(line)") }
    return value
}
@main
struct Tests {
    @MainActor static func main() {
        do {
            try run()
        } catch {
            FileHandle.standardError.write(Data("FAIL after \(checks) checks: \(error)\n".utf8))
            exit(1)
        }
    }

    @MainActor private static func run() throws {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--read-test-drag" {
            try readTestDrag(try unwrap(UUID(uuidString: CommandLine.arguments[2])))
            return
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--replace-test-copy" {
            try replaceTestCopy(try unwrap(UUID(uuidString: CommandLine.arguments[2])))
            return
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ClipsTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--check-build" {
            try checkBuild(at: URL(fileURLWithPath: CommandLine.arguments[2]), dir: dir)
            print("PASS \(checks) package checks")
            return
        }
        if CommandLine.arguments.contains("--measure") {
            let result = CommandLine.arguments.count == 3 ? URL(fileURLWithPath: CommandLine.arguments[2]) : nil
            try measureResponsiveness(dir, result: result)
            print("PASS \(checks) measurement checks")
            return
        }
        try checkStorage(dir)
        try checkClipboard()
        try checkRules()
        try checkSnippets()
        try checkXMLAudit(dir)
        try checkIntegration(dir)
        try checkReleaseUpdates(dir)
        try checkSearchDeletion()
        try checkClipyTransfer(dir)
        try checkMedia(dir)
        try checkTimers()
        try checkAdditionalFormats(dir)
        try checkAudit(dir)
        try checkHistoryBatches(dir)
        try checkOptimizations(dir)
        try checkNewFeatures()
        try checkCaptureModes()
        try checkMixedObjects()
        try checkGroupIntegrity(dir)
        try checkSourceBoundaries(dir)
        try checkBodyEncoding(dir)
        try checkVisibleHistory()
        try checkMenuInvalidation()
        try checkPrivateStorage(dir)
        try checkRankUpdates(dir)
        try checkSnippetActivation()
        try checkLargeSnippetEdits(dir)
        try checkMediaOverflow()
        try checkSearchNormalization()
        try checkDisplayLabels()
        try checkUTF8SearchBoundaries()
        try checkExtendedSearch()
        try checkCycleAndRules()
        try checkMemoryHistory(dir)
        try checkOrganization()
        try checkPortableArchive(dir)
        try checkTextActions()
        try checkImageActions()
        try checkFileActions(dir)
        try checkActionInterface(dir)
        try checkPanelLayout()
        try checkMigration(dir)
        try checkFolderTree()
        print("PASS \(checks) checks")
    }

    static func checkStorage(_ dir: URL) throws {
        let key = SymmetricKey(size: .bits256)
        let url = dir.appendingPathComponent("v.sqlite")
        let marker = "ClipsProbe-0123456789-abcdefghijk"
        let t = Date(timeIntervalSince1970: 100)
        let folders = [Folder(name: marker, snippets: [Snippet(name: "name", text: marker)])]
        var p = Preferences()
        do {
            let v = try Vault(url: url, key: key)
            let lib = try Library(v)
            try lib.saveFolders(folders)
            let a = try unwrap(lib.insert(Payload(text: marker), prefs: p, date: t))
            let b = try unwrap(lib.insert(Payload(text: "B"), prefs: p, date: t))
            try expect(lib.records.map(\.id) == [b, a], "created same second")
            try lib.touch(a, prefs: p)
            try expect(lib.records.first?.id == a, "recent entry comes first")
            p.sort = .created
            try lib.apply(p)
            try expect(lib.records.first?.id == b, "created order")
            p.duplicates = .keep
            try lib.insert(Payload(text: marker), prefs: p)
            p.duplicates = .ignore
            try expect(try lib.insert(Payload(text: marker), prefs: p) == nil, "ignore works after keep")
            try expect(lib.records.count == 3, "kept duplicates")
            try expect(try lib.payload(a).text == marker, "payload decrypt")
            try lib.recognize(a, text: marker, prefs: p)
            try expect(lib.records.last?.recognized == marker, "OCR saved")
            try expect(lib.records.last?.matches(SearchWords("clipsprobe")) == true, "case insensitive index")
            try expect(lib.records.last?.matches(SearchWords("absent")) == false, "missing term")
            try mustFail("transaction rollback") {
                try v.transaction {
                    try v.remove("folders")
                    throw Issue.storage
                }
            }
            try expect(try lib.folders() == folders, "rolled back")
            try expect(try lib.insert(Payload(text: "personal", concealed: true), prefs: p) == nil, "concealed denied")
            p.protect = false
            let hidden = try unwrap(lib.insert(Payload(text: "personal", concealed: true), prefs: p))
            try expect(lib.records.first?.title == "" && lib.records.first?.id == hidden, "hidden preview")
            try expect(lib.records.first?.searchIndex == nil, "no index of a concealed item")
            let stored: Clip? = try v.get("clip/" + a.uuidString, as: Clip.self)
            try expect(stored?.searchIndex == nil, "derived search index not persisted")
            p.protect = true
            try lib.apply(p)
            try mustFail("purge protected") { _ = try lib.payload(hidden) }
            try lib.delete(b)
            try mustFail("delete payload") { _ = try lib.payload(b) }
        }
        try expect(try Data(contentsOf: url).range(of: Data(marker.utf8)) == nil, "no cleartext")
        try mustFail("wrong key") { _ = try Vault(url: url, key: SymmetricKey(size: .bits256)) }
        let lib = try Library(Vault(url: url, key: key))
        try expect(lib.records.count == 2, "reopened")
        try expect(lib.records.first?.matches(SearchWords("ClipsProbe")) == true, "index reconstructed on load")
        try expect(try lib.folders() == folders, "snippet round trip")
        p.maxItems = 1
        try lib.apply(p)
        try expect(lib.records.count == 1, "pruned at config")
        try lib.clear()
        try expect(lib.records.isEmpty, "cleared")
        try expect(try lib.folders() == folders, "snippets after clear")
        p.itemSize = 1
        try mustFail("per item size") {
            _ = try lib.insert(Payload(text: String(repeating: "A", count: mebibyte + 1)), prefs: p)
        }
        p.maxItems = 30
        p.maxSize = 1
        for char in ["a", "b", "c"] { try lib.insert(Payload(text: String(repeating: char, count: 450000)), prefs: p) }
        try expect(lib.records.count == 2, "prune by bytes")
        let broken = try Vault(key: key)
        let box = try broken.seal(folders, id: "folders")
        try broken.write(box, at: "moved")
        try mustFail("authenticated row label") { _ = try broken.get("moved", as: [Folder].self) }
        var corrupt = box
        corrupt[12] ^= 1
        try broken.write(corrupt, at: "folders")
        try mustFail("modified data") { _ = try broken.get("folders", as: [Folder].self) }
    }

    @MainActor static func checkClipboard() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var writer = BoardMonitor(board)
        var p = Preferences()
        let app = "org.example.Editor"
        try writer.write(Payload(text: "Pre-existing"), to: board)
        var reader = BoardMonitor(board)
        try expect(try reader.sample(board, active: app, prefs: p) == nil, "no import on start")
        try writer.write(Payload(text: "X"), to: board)
        try expect(try reader.sample(board, active: app, prefs: p)?.text == "X", "new change")
        try expect(try writer.sample(board, active: app, prefs: p) == nil, "own write ignored")
        try writer.write(Payload(text: "secret", concealed: true), to: board)
        try expect(try reader.sample(board, active: app, prefs: p) == nil, "concealed")
        p.protect = false
        let protected = try Payload(text: "s", concealed: true).plain()
        try writer.write(protected, to: board)
        try expect(try reader.sample(board, active: app, prefs: p)?.concealed == true, "preserved marker")
        p.excluded["test.ignored"] = "Example"
        var sourced = Payload(text: "Not retained")
        sourced.source = "test.ignored.helper"
        try writer.write(sourced, to: board)
        try expect(try reader.sample(board, active: app, prefs: p) == nil, "background source")
        _ = try reader.sample(board, active: "test.ignored", prefs: p)
        try writer.write(Payload(text: "Late change"), to: board)
        try expect(try reader.sample(board, active: app, prefs: p) == nil, "previous app")
        try writer.write(Payload(text: "Paused change"), to: board)
        _ = try reader.sample(board, active: app, prefs: p, suspended: true)
        try expect(try reader.sample(board, active: app, prefs: p) == nil, "skip on resume")
        let first = Flavor(BoardType.string.rawValue, Data("First".utf8))
        let second = Flavor(BoardType.string.rawValue, Data("Second".utf8))
        let rich = Flavor(BoardType.rtf.rawValue, Data("{\\rtf1 Second}".utf8))
        let mixed = Payload([[first], [second, rich]])
        try writer.write(mixed, to: board)
        let copy = try unwrap(reader.sample(board, active: app, prefs: p))
        try expect(copy.items.count == 2, "two items")
        try expect(!copy.items[0].contains(rich) && copy.items[1].contains(rich), "preserve rich item")
        try expect(try copy.plain().text == "First\nSecond", "two texts")
        try expect(mixed.fingerprint != Payload([[first, rich], [second]]).fingerprint, "boundaries in digest")
        let savedCount = board.changeCount
        try mustFail("image cannot be pasted as text") {
            _ = try Payload([[Flavor(BoardType.png.rawValue, Data([1]))]]).plain()
        }
        try expect(board.changeCount == savedCount, "no clear on invalid")
        try mustFail("stale write") { try reader.write(Payload(text: "outdated"), to: board, expected: savedCount - 1) }
        try writer.write(Payload(text: "Pending"), to: board)
        try reader.write(Payload(text: "Selected"), to: board)
        try expect(try reader.sample(board, active: app, prefs: p) == nil, "pending change during paste & delete")
        let item = NSPasteboardItem()
        item.setString("Demo", forType: .string)
        item.setData(Data(), forType: .temporary)
        board.clearContents()
        board.writeObjects([item])
        try expect(try reader.sample(board, active: app, prefs: p) == nil, "transient")
    }

    static func checkRules() throws {
        var p = Preferences()
        try mustFail("overlapping verbs") { try p.setModifier(.command, for: .remove) }
        try expect(try p.action([.option]) == nil, "no destructive default")
        try p.setModifier(.option, for: .remove)
        try expect(try p.action([.option]) == .remove, "single action")
        try mustFail("compound ambiguous") { _ = try p.action([.option, .command]) }
        try expect(try p.action([]) == nil, "default")
        try expect(!p.accepts([.string, .generated], active: nil, previous: nil, sources: []), "generated")
        try expect(!p.accepts([.string, .secret], active: nil, previous: nil, sources: []), "secret")
        try expect(p.accepts([.string, .remote], active: nil, previous: nil, sources: []), "handoff allowed")
        p.excludeRemote = true
        try expect(!p.accepts([.string, .remote], active: nil, previous: nil, sources: []), "handoff excluded")
        p.shortcuts.removeAll()
        p.maxItems = -1
        p.folderSize = 0
        p.normalize()
        try expect(p.shortcuts["settings"] != nil && p.maxItems == 1 && p.folderSize == 1, "valid prefs")
    }
}
