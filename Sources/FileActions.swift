import AppKit
import Darwin

/// A snapshot taken *before* asking the user. Both rename operations are
/// exclusive and relative to the same open parent, including rollback.
struct RenameRequest: Sendable {
    let source: URL
    let stamp: FileStamp
    let parent: URL
    private let device: dev_t
    private let directory: ino_t

    init(_ url: URL) throws {
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost",
            let stamp = FileStamp(url.path), !url.lastPathComponent.isEmpty,
            let attrs = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .volumeIsLocalKey, .isSymbolicLinkKey]),
            attrs.volumeIsLocal == true, attrs.isUbiquitousItem != true, attrs.isSymbolicLink != true
        else { throw Issue.unavailableFile }
        source = url
        self.stamp = stamp
        parent = url.deletingLastPathComponent()
        var folder = stat()
        guard lstat(parent.path, &folder) == 0, (folder.st_mode & S_IFMT) == S_IFDIR,
            access(parent.path, W_OK | X_OK) == 0
        else { throw Issue.fileWrite }
        device = folder.st_dev
        directory = folder.st_ino
    }

    func destination(_ name: String) throws -> URL {
        guard name != source.lastPathComponent, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            name.utf8.count <= 255, name != ".", name != "..", !name.contains("/"), !name.contains(":"),
            name.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw Issue.xml(tr("file.invalid")) }
        let target = parent.appendingPathComponent(name, isDirectory: false)
        var existing = stat()
        guard lstat(target.path, &existing) != 0, errno == ENOENT else { throw Issue.xml(tr("file.exists")) }
        return target
    }

    func move(_ target: URL, undo: Bool = false) throws {
        guard target.deletingLastPathComponent().path == parent.path else { throw Issue.format }
        let fd = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Issue.unavailableFile }
        defer { close(fd) }
        var dir = stat()
        guard fstat(fd, &dir) == 0, dir.st_dev == device, dir.st_ino == directory else { throw Issue.fileChanged }
        let from = (undo ? target : source).lastPathComponent
        let to = (undo ? source : target).lastPathComponent
        func same(_ name: String) -> Bool {
            var info = stat()
            return fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 && (info.st_mode & S_IFMT) == S_IFREG
                && info.st_dev == stamp.device && info.st_ino == stamp.inode
        }
        guard same(from), undo || FileStamp(source.path) == stamp else { throw Issue.fileChanged }
        guard renameatx_np(fd, from, fd, to, UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? Issue.xml(tr("file.exists")) : Issue.fileWrite
        }
        guard same(to) else {
            _ = renameatx_np(fd, to, fd, from, UInt32(RENAME_EXCL))
            throw Issue.fileChanged
        }
    }
}

extension Payload {
    func file(at index: Int) throws -> URL {
        guard !concealed, !remote, items.indices.contains(index),
            let representation = items[index].first(where: { $0.type == BoardType.fileURL.rawValue }),
            let url = Payload.localFile(representation.bytes)
        else { throw Issue.unavailableFile }
        return url
    }
    mutating func renameReferences(from url: URL, to target: URL) -> Bool {
        guard !remote else { return false }
        var changed = false
        for i in items.indices {
            guard let file = try? self.file(at: i), file.path == url.path else { continue }
            for j in items[i].indices {
                let item = items[i][j]
                if item.type == BoardType.fileURL.rawValue {
                    items[i][j] = Flavor(item.type, target.dataRepresentation)
                } else if item.type == BoardType.string.rawValue || item.type == BoardType.URL.rawValue,
                    let string = String(data: item.bytes, encoding: .utf8)
                {
                    let replacement: String
                    switch string {
                    case url.absoluteString: replacement = target.absoluteString
                    case url.path: replacement = target.path
                    case url.lastPathComponent: replacement = target.lastPathComponent
                    default: continue
                    }
                    items[i][j] = Flavor(item.type, Data(replacement.utf8))
                }
            }
            changed = true
        }
        return changed
    }
}
