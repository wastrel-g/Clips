import AppKit
import CryptoKit

func checkFileActions(_ dir: URL) throws {
    let source = dir.appendingPathComponent("пример 1.png")
    let target = dir.appendingPathComponent("снимок.png")
    let other = dir.appendingPathComponent("занято.png")
    let original = Data([123, 12, 1, 3])
    try original.write(to: source)
    try Data([2]).write(to: other)
    let request = try RenameRequest(source)
    for name in [".", "..", "", "a:b", "a/b", "a\u{0}c", other.lastPathComponent] {
        try mustFail("bad or occupied file name") { _ = try request.destination(name) }
    }
    try expect(
        try Data(contentsOf: source) == original && Data(contentsOf: other) == Data([2]),
        "validation or cancellation does nothing")
    let long = String(repeating: "я", count: 70) + ".txt"
    try expect(try request.destination(long).lastPathComponent == long, "file names are not limited to label length")
    try mustFail("file system name limit") { _ = try request.destination(String(repeating: "я", count: 128)) }
    let symlink = dir.appendingPathComponent("alias.png")
    try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: source)
    try mustFail("decline symlinks") { _ = try RenameRequest(symlink) }
    try expect(Media.localImage(symlink, limit: 4096) == nil, "no automatic read through symlinks")
    let key = SymmetricKey(size: .bits256)
    let dbURL = dir.appendingPathComponent("rename.sqlite")
    let db = try Library(Vault(url: dbURL, key: key))
    let prefs = Preferences()
    let file = Flavor(BoardType.fileURL.rawValue, source.dataRepresentation)
    let path = Flavor(BoardType.string.rawValue, Data(source.path.utf8))
    let id = try unwrap(db.insert(Payload([[file, path]]), prefs: prefs))
    let group = try unwrap(
        db.insert(Payload([[Flavor(BoardType.fileURL.rawValue, other.dataRepresentation)], [file]]), prefs: prefs))
    try db.organize(.toggle(id, .tag, "Важно"), prefs: prefs)
    try db.organize(.toggle(group, .collection, "Файлы"), prefs: prefs)
    try db.setPinned(true, captureID: id, prefs: prefs)
    let temporaryID = try unwrap(db.insert(Payload([[file]]), prefs: prefs))
    try db.organize(.toggle(temporaryID, .tag, "Undo"), prefs: prefs)
    let undo = try unwrap(db.removeForUndo(temporaryID, captureID: temporaryID))
    try mustFail("late DB failure compensates native rename") {
        try db.renameFile(request, name: target.lastPathComponent, capture: id, index: 0, prefs: prefs) {
            guard FileManager.default.fileExists(atPath: target.path) else { return }
            throw Issue.storage
        }
    }
    try expect(
        try Data(contentsOf: source) == original && !FileManager.default.fileExists(atPath: target.path)
            && db.payload(id).file(at: 0).path == source.path, "rollback preserves references and original bytes")
    let stale = try RenameRequest(source)
    try original.write(to: source, options: .atomic)
    try mustFail("changed inode") {
        try db.renameFile(stale, name: target.lastPathComponent, capture: id, index: 0, prefs: prefs)
    }
    let fresh = try RenameRequest(source)
    try db.renameFile(fresh, name: target.lastPathComponent, capture: group, index: 1, prefs: prefs)
    try db.restore(undo, prefs: prefs)
    let after = try Library(Vault(url: dbURL, key: key))
    try expect(
        try after.payload(temporaryID).file(at: 0).path == target.path
            && after.records.first(where: { $0.id == temporaryID })?.tags == ["Undo"],
        "undo follows file rename without losing marks")
    try expect(
        try Data(contentsOf: target) == original && after.payload(id).text == target.path
            && after.payload(group).file(at: 1).path == target.path
            && after.payload(group).file(at: 0).path == other.path, "all linked references updated")
    try expect(
        after.records.first(where: { $0.id == id && $0.isPinned })?.tags == ["Важно"]
            && after.records.first(where: { $0.id == group })?.collections == ["Файлы"], "retain organization")
    let bound = try RenameRequest(target)
    let proposed = try bound.destination("collision.png")
    try Data([8, 1]).write(to: proposed)
    try mustFail("late collision never overwrites") { try bound.move(proposed) }
    try expect(try Data(contentsOf: target) == original && Data(contentsOf: proposed) == Data([8, 1]), "no overwrites")
}
