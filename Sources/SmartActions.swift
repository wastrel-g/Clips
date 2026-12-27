import AppKit

enum SmartAction: Sendable {
    case edit, preview, cleanURL, openURL
    case qr(link: Bool)
    case image, readQR, ocr
    case reveal, rename, path
    case json(JSONText.Mode)
    case color(ColorStyle)
    case text(TextChange)
    case layout(TextLayout, TextLayout)
    case cleanup(Cleanup)

    var title: String {
        switch self {
        case .edit: return tr("edit.before.pasting")
        case .preview: return tr("preview")
        case .cleanURL: return tr("link.clean")
        case .openURL: return tr("link.browser")
        case .qr(let link): return link ? tr("qr.link") : tr("qr.text")
        case .image: return tr("image.convert")
        case .readQR: return tr("read.qr.code")
        case .ocr: return tr("copy.text.from.image")
        case .reveal: return tr("file.finder")
        case .rename: return tr("file.rename")
        case .path: return tr("copy.path")
        case .json(let mode):
            switch mode {
            case .check: return tr("json.check")
            case .pretty: return tr("json.pretty")
            case .compact: return tr("json.compact")
            }
        case .color(let style): return style.rawValue
        case .text(let change): return change.title
        case .layout(let from, let to): return from.rawValue + " → " + to.rawValue
        case .cleanup(let clean): return clean.title
        }
    }

    struct Output: Sendable {
        var text: String = ""
        var note: String?
        var image: EncodedImage?
        var preview: CGImage?
        var source: String?
        var original: Payload?
        var stamp: Media.Input?
        var keyboards: [TextLayout.Keyboard] = []
    }

    func apply(
        _ original: Payload, index: Int, prefs: Preferences, recipe: ImageRecipe? = nil,
        keyboard: TextLayout.Keyboard = .mac
    ) throws -> Output {
        guard original.items.indices.contains(index), !original.concealed, !original.isExcluded(by: prefs),
            !original.remote || !prefs.excludeRemote
        else { throw Issue.privacy }
        let one = Payload([original.items[index]], source: original.source(at: index), remote: original.remote)
        try Task.checkCancellation()
        switch self {
        case .image:
            guard prefs.enabled.contains(.image), let recipe else { throw Issue.privacy }
            var p = prefs
            p.thumbnails = true
            guard let stamp = Media.Input(one, prefs: p), let bytes = Media.image(one, prefs: p), stamp.isCurrent
            else { throw Issue.unavailableFile }
            let image = try recipe.apply(bytes)
            guard stamp.isCurrent else { throw Issue.fileChanged }
            return Output(image: image, stamp: stamp)
        case .preview:
            if let text = one.excerpt(160_000) {
                return Output(text: text.value, note: text.more ? tr("action.excerpt") : nil, original: one)
            }
            if one.kind == .files { return Output(text: try one.file(at: 0).path, original: one) }
            guard prefs.enabled.contains(.image) else { throw Issue.privacy }
            var p = prefs
            p.thumbnails = true
            guard let stamp = Media.Input(one, prefs: p), let bytes = Media.image(one, prefs: p),
                let bitmap = Media.scaled(bytes, pixels: 720), stamp.isCurrent
            else { throw Issue.read }
            // The panel displays a bitmap and submits the untouched original.
            // There is no exported file to encode and decode for this action.
            return Output(preview: bitmap, original: one, stamp: stamp)
        case .cleanURL:
            guard let link = one.webLink, let (cleaned, count) = link.cleaned() else {
                throw Issue.xml(tr("link.unsafe"))
            }
            return Output(text: cleaned, note: tr("link.removed", count), source: link.source)
        case .qr(true):
            guard let link = one.webLink else { throw Issue.processing }
            return Output(image: try LocalQR.generate(link.source))
        case .path: return Output(text: try one.file(at: 0).path)
        case .openURL, .readQR, .rename, .reveal, .ocr: throw Issue.processing
        default: break
        }
        guard let input = one.text, !input.isEmpty else { throw Issue.noText }
        guard input.utf8.count <= 16 * mebibyte else { throw Issue.tooLarge }
        let text: String
        var hint: String?
        var keyboards = [TextLayout.Keyboard]()
        switch self {
        case .edit: text = input
        case .json(let mode):
            text = try JSONText.transform(input, mode: mode)
            hint = tr("json.valid")
        case .color(let style): text = try style.converted(input, prefs: prefs)
        case .text(let change): text = try change.apply(input)
        case .layout(let from, let to):
            keyboards = from.options(input, to: to)
            text = from.convert(input, to: to, keyboard: keyboard)
        case .cleanup(let cleanup): text = cleanup.apply(input)
        case .qr(false): return Output(image: try LocalQR.generate(input))
        default: throw Issue.processing
        }
        try Task.checkCancellation()
        guard !text.isEmpty else { throw Issue.noText }
        guard text.utf8.count <= prefs.itemSize * mebibyte else { throw Issue.tooLarge }
        return Output(text: text, note: hint, keyboards: keyboards)
    }
}

extension Payload {
    var webLink: WebLink? {
        if let encoded = items.first?.first(where: { $0.type == BoardType.URL.rawValue }),
            let address = String(data: encoded.bytes, encoding: .utf8), let link = WebLink(address)
        {
            return link
        }
        return text.flatMap(WebLink.init)
    }
}

struct ActionObject: Sendable {
    struct Section: Sendable {
        let title: String?
        let items: [SmartAction]
    }
    let index: Int
    let kind: Kind
    var sections = [Section]()

    /// Only small action descriptors leave the worker. The original is re-read
    /// and checked by capture ID when a command is actually invoked.
    static func describe(_ body: Payload, prefs: Preferences) throws -> [ActionObject] {
        guard !body.concealed, !body.isExcluded(by: prefs), !(body.remote && prefs.excludeRemote) else {
            throw Issue.privacy
        }
        var result = [ActionObject]()
        for (i, group) in body.items.enumerated() {
            try Task.checkCancellation()
            let one = Payload([group], source: body.source(at: i), remote: body.remote)
            var object = ActionObject(index: i, kind: one.kind)
            var direct = [SmartAction]()
            let file = try? one.file(at: 0)
            var isImage = group.contains { BoardType($0.type).kind == .image }
            if let file {
                direct.append(.path)
                if FileManager.default.fileExists(atPath: file.path) {
                    direct.append(.reveal)
                    if (try? RenameRequest(file)) != nil { direct.append(.rename) }
                    if Media.isImageName(file.lastPathComponent), FileStamp(file.path) != nil { isImage = true }
                }
            }
            if isImage && prefs.enabled.contains(.image) {
                direct += [.image, .readQR]
                if prefs.ocr { direct.append(.ocr) }
            }
            let link = one.webLink
            if let link {
                if link.cleaned() != nil { direct.append(.cleanURL) }
                direct.append(.openURL)
                if link.source.utf8.count <= LocalQR.maxBytes { direct.append(.qr(link: true)) }
            }
            if let text = one.text, !text.isEmpty {
                if body.items.count > 1 { direct += [.preview, .edit] }
                if text != link?.source && text.utf8.count <= LocalQR.maxBytes { direct.append(.qr(link: false)) }
                if let first = text.first(where: { !$0.isWhitespace }),
                    "{[\"-0123456789".contains(first)
                        || ["true", "false", "null"].contains(text)
                {
                    object.sections.append(
                        Section(title: "JSON", items: [.json(.check), .json(.pretty), .json(.compact)]))
                }
                if Swatch.parse(text, prefs: prefs) != nil {
                    object.sections.append(
                        Section(title: tr("color.convert"), items: ColorStyle.allCases.map(SmartAction.color)))
                }
                object.sections.append(
                    Section(title: tr("text.change"), items: TextChange.allCases.map(SmartAction.text)))
                var layouts = [SmartAction]()
                for from in TextLayout.allCases {
                    for to in TextLayout.allCases where from != to { layouts.append(.layout(from, to)) }
                }
                object.sections.append(Section(title: tr("layout.fix"), items: layouts))
                if prefs.quickActions != false {
                    object.sections.append(
                        Section(title: tr("clean.title"), items: Cleanup.allCases.map(SmartAction.cleanup)))
                }
            }
            if !direct.isEmpty { object.sections.insert(Section(title: nil, items: direct), at: 0) }
            if !object.sections.isEmpty { result.append(object) }
        }
        return result
    }
}
