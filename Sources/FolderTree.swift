import Foundation

/// Folders keep their stable IDs. The array order is also the order among siblings.
struct FolderTree {
    private(set) var ordered = [Folder]()
    private(set) var children = [UUID?: [Folder]]()
    private(set) var paths = [UUID: String]()
    private(set) var depths = [UUID: Int]()
    private(set) var active = Set<UUID>()

    init(_ folders: [Folder]) {
        children = Dictionary(grouping: folders, by: \.parentID)
        var pending = Array((children[nil] ?? []).reversed())
        while let folder = pending.popLast() {
            let id = folder.id
            guard depths[id] == nil else { continue }
            let depth = folder.parentID.flatMap { depths[$0] }.map { $0 + 1 } ?? 0
            guard depth <= 32 else { continue }
            depths[id] = depth
            let prefix = folder.parentID.flatMap { paths[$0] }.map { $0 + " / " } ?? ""
            paths[id] = prefix + folder.displayName.clipped(255)
            if folder.enabled && (folder.parentID.map(active.contains) ?? true) { active.insert(id) }
            ordered.append(folder)
            if let nested = children[id] { pending.append(contentsOf: nested.reversed()) }
        }
    }

    func descendants(of root: UUID) -> Set<UUID> {
        var result: Set<UUID> = [root]
        var pending = [root]
        while let id = pending.popLast() {
            for child in children[id] ?? [] where result.insert(child.id).inserted { pending.append(child.id) }
        }
        return result
    }

    static func validate(_ folders: [Folder]) throws {
        guard FolderTree(folders).ordered.count == folders.count else { throw Issue.format }
        var identifiers = Set(folders.map(\.id))
        for folder in folders {
            for item in folder.snippets where !identifiers.insert(item.id).inserted { throw Issue.format }
        }
    }

    static func moving(_ id: UUID, under destination: UUID?, in folders: [Folder]) throws -> [Folder] {
        let tree = FolderTree(folders)
        guard let source = folders.firstIndex(where: { $0.id == id }),
            destination.map({ tree.depths[$0] != nil && !tree.descendants(of: id).contains($0) }) ?? true
        else { throw Issue.format }
        var result = folders
        var item = result.remove(at: source)
        item.parentID = destination
        result.append(item)
        try validate(result)
        return result
    }

    static func removing(_ id: UUID, in folders: [Folder], moveTo target: UUID?) throws -> [Folder] {
        let tree = FolderTree(folders)
        let affected = tree.descendants(of: id)
        guard let source = folders.first(where: { $0.id == id }) else { throw Issue.missing }
        guard let target else { return folders.filter { !affected.contains($0.id) } }
        var next = folders.filter { $0.id != id }
        guard !affected.contains(target), let index = next.firstIndex(where: { $0.id == target }) else {
            throw Issue.format
        }
        next[index].snippets += source.snippets
        for i in next.indices where next[i].parentID == id { next[i].parentID = target }
        try validate(next)
        return next
    }
}
