import Foundation

/// A document is also a valid standalone Clipy collection. A multi-file export
/// adds just enough information to rejoin a folder crossing a part boundary.
enum SnippetXML {
    static let maxBytes = 16 * mebibyte
    private static let maxItems = 10000
    private static let maxFolders = 1000
    private struct Part {
        var body = ""
        var continued = false
        var itemCount = 0
        var folderCount = 0
    }
    private static func escaped(_ value: String) throws -> String {
        guard
            !value.unicodeScalars.contains(where: {
                $0.value < 32 && ![9, 10, 13].contains($0.value) || $0.value == 65534 || $0.value == 65535
            })
        else {
            throw Issue.xml(
                tr("text.contains.a.character.that.xml"))
        }
        if !value.utf8.contains(where: { $0 == 38 || $0 == 60 || $0 == 62 || $0 == 13 }) { return value }
        // Avoid millions of one-character XMLParser callbacks on large snippets with markup.
        if value.utf8.count >= 4096, !value.utf8.contains(13), !value.contains("]]>"),
            value.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil,
            value.range(of: "<!ENTITY", options: .caseInsensitive) == nil
        {
            return "<![CDATA[" + value + "]]>"
        }
        return value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\r", with: "&#13;")
    }
    static func encode(_ folders: [Folder]) throws -> Data {
        let parts = try encodeParts(folders)
        guard parts.count == 1 else { throw Issue.tooLarge }
        return parts[0]
    }

    static func encodeParts(_ source: [Folder], compatible: Bool = false) throws -> [Data] {
        try FolderTree.validate(source)
        let tree = FolderTree(source)
        let folders =
            compatible
            ? tree.ordered.map { folder -> Folder in
                var flat = folder
                flat.name = tree.paths[folder.id] ?? folder.name
                flat.parentID = nil
                flat.enabled = tree.active.contains(folder.id)
                return flat
            } : source
        var parts = [Part]()
        var part = Part()
        let end = "</snippets></folder>\n"
        // Reserve space for the declaration, part attributes and closing elements.
        let budget = maxBytes - 512
        for folder in folders {
            try Task.checkCancellation()
            func attributes(_ chord: KeyChord?) -> String {
                chord.map { " code=\"\($0.code)\" modifiers=\"\($0.flags)\"" } ?? ""
            }
            func identity(_ id: UUID) -> String { compatible ? "" : " id=\"\(id.uuidString)\"" }
            let parent = folder.parentID.map { " parent=\"\($0.uuidString)\"" } ?? ""
            let key = attributes(folder.shortcut) + identity(folder.id) + parent
            let head = try
                "<folder enabled=\"\(folder.enabled)\"\(key)><title>\(escaped(folder.name))</title><snippets>\n"
            guard head.utf8.count < budget else { throw Issue.tooLarge }
            var opened = false
            for item in folder.snippets {
                try Task.checkCancellation()
                guard item.text.utf8.count <= mebibyte else {
                    throw Issue.xml(
                        tr("snippet.is.too.large", item.name.clipped(60)))
                }
                let row = try
                    "<snippet enabled=\"\(item.enabled)\" macros=\"\(item.macros)\"\(attributes(item.shortcut))><title>\(escaped(item.name))</title><content>\(escaped(item.text))</content></snippet>\n"
                guard head.utf8.count + row.utf8.count <= budget else { throw Issue.tooLarge }
                if part.itemCount == maxItems || (!opened && part.folderCount == maxFolders)
                    || part.body.utf8.count + (opened ? 0 : head.utf8.count) + row.utf8.count > budget
                {
                    if opened { part.body += end }
                    parts.append(part)
                    part = Part(continued: opened)
                    opened = false
                }
                if !opened {
                    part.body += head
                    part.folderCount += 1
                    opened = true
                }
                part.body += row
                part.itemCount += 1
            }
            if !opened {
                if part.folderCount == maxFolders || part.body.utf8.count + head.utf8.count > budget {
                    parts.append(part)
                    part = Part()
                }
                part.body += head
                part.folderCount += 1
            }
            part.body += end
        }
        parts.append(part)
        let batch = UUID().uuidString
        let files = try parts.enumerated().map { index, part -> Data in
            try Task.checkCancellation()
            let fields =
                parts.count > 1
                ? " batch=\"\(batch)\" part=\"\(index+1)\" total=\"\(parts.count)\" continued=\"\(part.continued)\""
                : ""
            let data = Data(
                ("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<folders\(fields)>\n" + part.body + "</folders>\n").utf8)
            guard data.count <= maxBytes else { throw Issue.tooLarge }
            return data
        }
        let decoded = try decodeParts(files)
        let sameTree = zip(folders, decoded).allSatisfy { $0.id == $1.id && $0.parentID == $1.parentID }
        guard decoded.count == folders.count, compatible || sameTree,
            zip(folders, decoded).allSatisfy({ $0.shortcut == $1.shortcut && $0.equivalent(to: $1) })
        else {
            throw Issue.xml(
                tr("xml.didn.t.round.trip.the"))
        }
        return files
    }

    static func decode(_ data: Data) throws -> [Folder] { try decodeParts([data]) }
    private static func parse(_ data: Data) throws -> Reader {
        try Task.checkCancellation()
        guard data.count <= maxBytes else { throw Issue.tooLarge }
        guard data.range(of: Data([0])) == nil, let source = String(data: data, encoding: .utf8) else {
            throw Issue.format
        }
        // Both declarations require the same literal ASCII delimiter in valid UTF-8.
        // Leave the original case-insensitive checks intact for comments and CDATA too.
        if data.range(of: Data("<!".utf8)) != nil {
            guard source.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil,
                source.range(of: "<!ENTITY", options: .caseInsensitive) == nil
            else { throw Issue.format }
        }
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        let ok = parser.parse()
        try Task.checkCancellation()
        if let error = reader.failure { throw error }
        guard ok, reader.root, reader.path.isEmpty, parser.parserError == nil else { throw Issue.format }
        return reader
    }

    static func decodeParts(_ data: [Data]) throws -> [Folder] {
        guard !data.isEmpty else { throw Issue.format }
        let parts = try data.map(parse).sorted { $0.position < $1.position }
        if parts.count == 1, let first = parts.first, first.batch == nil {
            try FolderTree.validate(first.folders)
            return first.folders
        }
        let problem = Issue.xml(
            tr("select.every.part.of.one.xml"))
        guard let batch = parts.first?.batch else { throw problem }
        var result = [Folder]()
        for (i, part) in parts.enumerated() {
            try Task.checkCancellation()
            guard part.batch == batch, part.total == parts.count, part.position == i + 1 else { throw problem }
            if part.continued {
                guard let previous = result.last, let first = part.folders.first, previous.name == first.name,
                    previous.enabled == first.enabled, previous.shortcut == first.shortcut,
                    previous.parentID == first.parentID,
                    !part.hasIdentifiers || previous.id == first.id
                else { throw problem }
                result[result.count - 1].snippets += first.snippets
                result += part.folders.dropFirst()
            } else {
                result += part.folders
            }
        }
        try FolderTree.validate(result)
        return result
    }

    static func read(_ urls: [URL]) throws -> [Folder] {
        var total = 0
        let input = try urls.map { url -> Data in
            try Task.checkCancellation()
            guard let stamp = FileStamp(url.path), stamp.size <= maxBytes else { throw Issue.tooLarge }
            total += Int(stamp.size)
            guard total <= Vault.maximumRecordBytes * 6, urls.count <= 256 else { throw Issue.tooLarge }
            let stream = try FileHandle(forReadingFrom: url)
            defer { try? stream.close() }
            guard let data = try stream.read(upToCount: maxBytes + 1), data.count == stamp.size,
                FileStamp(url.path) == stamp
            else { throw Issue.format }
            return data
        }
        let folders = try decodeParts(input)
        guard !folders.isEmpty else { throw Issue.format }
        return folders
    }

    static func write(_ files: [Data], to url: URL) throws {
        try Task.checkCancellation()
        if files.count == 1 {
            try files[0].write(to: url, options: .atomic)
            return
        }
        let fm = FileManager.default
        let temporary = url.deletingLastPathComponent().appendingPathComponent(
            ".Snippets-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(
            at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temporary) }
        for (i, file) in files.enumerated() {
            try Task.checkCancellation()
            try file.write(to: temporary.appendingPathComponent(String(format: "Snippets-%03d.xml", i + 1)))
        }
        try Task.checkCancellation()
        try fm.moveItem(at: temporary, to: url)
    }

    /// XMLParser delivers whitespace-only fields intact, including numeric CR references.
    private final class Reader: NSObject, XMLParserDelegate {
        var folders = [Folder]()
        var path = [String]()
        var root = false
        var failure: Error?
        var position = 1, total = 1
        var batch: UUID?
        var hasIdentifiers = false
        var continued = false
        private var folder: Folder?
        private var snippet: Snippet?
        private var visited = [Set<String>]()
        private var value = ""
        private var count = 0
        private func reject(_ parser: XMLParser, _ element: String) {
            if failure == nil {
                let name = element.clipped(64)
                failure = Issue.xml(
                    tr("xml.invalid.element", parser.lineNumber, name))
            }
            parser.abortParsing()
        }
        func parser(
            _ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?,
            attributes attrs: [String: String]
        ) {
            if Task.isCancelled {
                parser.abortParsing()
                return
            }
            func identifier(_ name: String) throws -> UUID? {
                guard let raw = attrs[name] else { return nil }
                guard let id = UUID(uuidString: raw) else { throw Issue.format }
                return id
            }
            func shortcut() throws -> KeyChord? {
                if attrs["code"] != nil || attrs["modifiers"] != nil {
                    guard let c = UInt32(attrs["code"] ?? ""), let flags = UInt32(attrs["modifiers"] ?? ""),
                        c < 128, flags & (KeyChord.cmd | KeyChord.opt | KeyChord.ctrl) != 0,
                        flags & ~(KeyChord.cmd | KeyChord.opt | KeyChord.ctrl | KeyChord.shift) == 0
                    else { throw Issue.format }
                    return KeyChord(code: c, flags: flags)
                }
                return nil
            }
            func flag(_ name: String, _ fallback: Bool) throws -> Bool {
                switch attrs[name] {
                case nil: return fallback
                case "true", "1": return true
                case "false", "0": return false
                default: throw Issue.format
                }
            }
            do {
                if !visited.isEmpty {
                    let inserted = visited[visited.count - 1].insert(element).inserted
                    if !inserted && !["folder", "snippet"].contains(element) { throw Issue.format }
                }
                switch (path.last, element) {
                case (nil, "folders") where !root:
                    root = true
                    if ["batch", "part", "total", "continued"].contains(where: { attrs[$0] != nil }) {
                        guard let batch = UUID(uuidString: attrs["batch"] ?? ""),
                            let position = Int(attrs["part"] ?? ""), let total = Int(attrs["total"] ?? ""),
                            position > 0, position <= total
                        else { throw Issue.format }
                        self.batch = batch
                        self.position = position
                        self.total = total
                        continued = try flag("continued", false)
                    }
                case ("folders", "folder"):
                    guard folders.count < maxFolders else { throw Issue.tooLarge }
                    var f = Folder(name: "", enabled: try flag("enabled", true))
                    if let id = try identifier("id") {
                        f.id = id
                        hasIdentifiers = true
                    }
                    f.parentID = try identifier("parent")
                    f.shortcut = try shortcut()
                    folder = f
                case ("folder", "snippets"): break
                case ("snippets", "snippet"):
                    count += 1
                    guard count <= maxItems else { throw Issue.tooLarge }
                    snippet = try Snippet(
                        name: "", enabled: flag("enabled", true), macros: flag("macros", false), shortcut: shortcut())
                case ("folder", "title"), ("snippet", "title"), ("snippet", "content"): value = ""
                default: throw Issue.format
                }
                visited.append([])
                path.append(element)
            } catch Issue.tooLarge {
                failure = Issue.tooLarge
                parser.abortParsing()
            } catch { reject(parser, element) }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if Task.isCancelled {
                parser.abortParsing()
                return
            }
            if path.last == "title" || path.last == "content" {
                value += string
                if value.utf8.count > mebibyte {
                    failure = Issue.tooLarge
                    parser.abortParsing()
                }
            } else if string.contains(where: { !$0.isWhitespace }) {
                reject(parser, path.last ?? "folders")
            }
        }
        func parser(_ parser: XMLParser, foundIgnorableWhitespace string: String) {
            self.parser(parser, foundCharacters: string)
        }
        func parser(_ parser: XMLParser, foundCDATA data: Data) {
            if let value = String(data: data, encoding: .utf8) {
                self.parser(parser, foundCharacters: value)
            } else {
                reject(parser, "CDATA")
            }
        }
        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            guard path.popLast() == element, let seen = visited.popLast() else {
                reject(parser, element)
                return
            }
            switch element {
            case "title":
                if path.last == "folder" { folder?.name = value } else { snippet?.name = value }
            case "content": snippet?.text = value
            case "snippet":
                guard seen == ["title", "content"], let snippet else {
                    reject(parser, element)
                    return
                }
                folder?.snippets.append(snippet)
                self.snippet = nil
            case "folder":
                guard seen == ["title", "snippets"], let folder else {
                    reject(parser, element)
                    return
                }
                folders.append(folder)
                self.folder = nil
            default: break
            }
        }
    }
}

struct FolderMerge: Sendable {
    private(set) var folders: [Folder]
    private(set) var duplicates = 0
    private(set) var conflicts = 0
    private(set) var added = 0
    private(set) var omitted = [String]()
    init(existing: [Folder], incoming: [Folder], shortcuts: [String: KeyChord], keepDuplicates: Bool = false) {
        folders = existing
        let enabled = FolderTree(existing).active
        let tree = FolderTree(incoming)
        var assigned = Set(shortcuts.values).union(existing.filter { enabled.contains($0.id) }.compactMap(\.shortcut))
        for folder in existing where enabled.contains(folder.id) {
            assigned.formUnion(folder.snippets.filter(\.enabled).compactMap(\.shortcut))
        }
        var previous = Set<UUID>()
        var occupied = Set(existing.map(\.id) + existing.flatMap { $0.snippets.map(\.id) })
        var remap = [UUID: UUID]()
        for var folder in tree.ordered {
            let original = folder.id
            let active = tree.active.contains(original)
            if let parent = folder.parentID { folder.parentID = remap[parent] ?? parent }
            if let same = existing.first(where: {
                !previous.contains($0.id) && $0.parentID == folder.parentID && $0.equivalent(to: folder)
                    && ($0.shortcut == folder.shortcut
                        || ($0.shortcut == nil && folder.shortcut.map { assigned.contains($0) } == true))
            }) {
                previous.insert(same.id)
                duplicates += 1
                if !keepDuplicates {
                    remap[original] = same.id
                    continue
                }
            } else if existing.contains(where: { $0.parentID == folder.parentID && $0.name == folder.name }) {
                conflicts += 1
            } else {
                added += 1
            }
            if active, let shortcut = folder.shortcut, !assigned.insert(shortcut).inserted {
                omitted.append(folder.displayName + "  " + shortcut.label)
                folder.shortcut = nil
            }
            if active {
                for i in folder.snippets.indices where folder.snippets[i].enabled {
                    if let key = folder.snippets[i].shortcut, !assigned.insert(key).inserted {
                        omitted.append(folder.snippets[i].name + "  " + key.label)
                        folder.snippets[i].shortcut = nil
                    }
                }
            }
            if !occupied.insert(original).inserted {
                folder.id = UUID()
                occupied.insert(folder.id)
            }
            remap[original] = folder.id
            for j in folder.snippets.indices where !occupied.insert(folder.snippets[j].id).inserted {
                folder.snippets[j].id = UUID()
                occupied.insert(folder.snippets[j].id)
            }
            folders.append(folder)
        }
    }
    func validate() throws {
        try FolderTree.validate(folders)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let size = try encoder.encode(folders).count + 28
        if size > Vault.maximumRecordBytes { throw Issue.size(size, Vault.maximumRecordBytes) }
    }
}
