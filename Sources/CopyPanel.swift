import AppKit
import UniformTypeIdentifiers
import Vision

enum CopyAction: Sendable {
    case edit
    case qr(Int)
    case smart(SmartAction, Int)
    var editing: Bool {
        switch self {
        case .edit, .smart(.edit, _): return true
        default: return false
        }
    }
    var readingCode: Bool {
        if case .qr = self { return true }
        return false
    }
    var converting: Bool {
        if case .smart(.image, _) = self { return true }
        return false
    }
    var title: String {
        if case .smart(let change, _) = self { return change.title }
        return editing ? tr("edit.before.pasting") : tr("read.qr.code")
    }

    nonisolated func values(_ body: Payload, prefs: Preferences) throws -> [String] {
        guard !body.concealed, !body.isExcluded(by: prefs), !(prefs.excludeRemote && body.remote) else {
            throw Issue.privacy
        }
        switch self {
        case .smart(let command, let i):
            return [try command.apply(body, index: i, prefs: prefs).text]
        case .edit:
            guard let text = body.text else { throw Issue.noText }
            return [text]
        case .qr(let index):
            guard prefs.enabled.contains(.image), body.items.indices.contains(index) else { throw Issue.privacy }
            var settings = prefs
            settings.thumbnails = true
            let part = Payload([body.items[index]], remote: body.remote)
            guard let data = Media.image(part, prefs: settings), data.count <= 16 * mebibyte,
                let bitmap = Media.scaled(data, pixels: 2600)
            else { throw Issue.read }
            try Task.checkCancellation()
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            try VNImageRequestHandler(cgImage: bitmap).perform([request])
            try Task.checkCancellation()
            return (request.results ?? []).compactMap(\.payloadStringValue).filter { !$0.isEmpty }
        }
    }
}

@MainActor
final class CopyPanel: NSObject, NSWindowDelegate {
    let window = PickerPanel(
        contentRect: NSRect(x: 0, y: 0, width: 458, height: 285),
        styleMask: [.nonactivatingPanel, .titled, .closable, .resizable], backing: .buffered, defer: false)
    private let note = NSTextField(wrappingLabelWithString: "")
    private let previous = NSTextField(labelWithString: "")
    private let choices = NSPopUpButton()
    private let scroll = NSScrollView()
    private let picture = NSImageView()
    private let swatch = NSImageView()
    private let copy = NSButton()
    private let paste = NSButton()
    private let save = NSButton()
    private let cancel = NSButton()
    private let format = NSPopUpButton()
    private let edge = NSTextField(string: "2048")
    private let quality = NSTextField(string: "82")
    private let qualityLabel = NSTextField(labelWithString: "%")
    private let convert = NSButton()
    private let settings = NSStackView()
    let text = NSTextView()
    private var values = [String]()
    private var task: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var original: NSImage?
    private var originalStamp: Media.Input?
    private let action: CopyAction
    private var content: Payload?
    private var preferences = Preferences()
    private var queue: DispatchQueue?
    private(set) var result: SmartAction.Output?
    var accept: ((Payload, Bool) throws -> Void)?
    var dismissed: ((Bool) -> Void)?
    var ready: Bool { copy.isEnabled }
    private var problem: Issue?
    private var loading = true
    private var submitted = false

    init(_ action: CopyAction) {
        self.action = action
        super.init()
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.hidesOnDeactivate = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        text.isRichText = false
        text.isEditable = action.editing
        text.isAutomaticLinkDetectionEnabled = false
        text.isAutomaticDataDetectionEnabled = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainerInset = NSSize(width: 8, height: 8)
        text.textContainer?.widthTracksTextView = true
        scroll.documentView = text
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.isHidden = !action.converting
        scroll.isHidden = action.converting
        picture.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        picture.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        previous.lineBreakMode = .byTruncatingMiddle
        previous.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        previous.maximumNumberOfLines = 1
        previous.isSelectable = true
        previous.font = .systemFont(ofSize: 12)
        previous.isHidden = true
        choices.target = self
        choices.action = #selector(selectChoice)
        choices.isHidden = true
        copy.isEnabled = false
        paste.isEnabled = false
        paste.isHidden = action.readingCode
        save.isHidden = true
        swatch.isHidden = true
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: 12)
        for (button, selector) in [
            (copy, #selector(copyText)), (paste, #selector(pasteText)),
            (cancel, #selector(close)), (save, #selector(saveImage)), (convert, #selector(convertImage)),
        ] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = selector
        }
        cancel.keyEquivalent = "\u{1B}"
        format.addItems(withTitles: ImageFormat.allCases.map(\.rawValue))
        format.target = self
        format.action = #selector(recipeChanged)
        for field in [edge, quality] {
            field.delegate = self
            field.alignment = .right
            field.widthAnchor.constraint(equalToConstant: field === edge ? 58 : 40).isActive = true
        }
        for item in [format, edge, NSTextField(labelWithString: "px"), quality, qualityLabel, NSView(), convert]
            as [NSView]
        {
            settings.addArrangedSubview(item)
        }
        settings.isHidden = !action.converting
        quality.isHidden = true
        qualityLabel.isHidden = true
        convert.isEnabled = false
        let buttons = NSStackView(views: [cancel, swatch, NSView(), save, copy, paste])
        buttons.spacing = 4
        let stack = NSStackView(views: [note, previous, choices, settings, scroll, picture, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        window.contentView = stack
        for view in [note, previous, settings, scroll, picture, buttons] as [NSView] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
        }
        let size: NSSize
        switch action {
        case .smart(.color, _): size = NSSize(width: 492, height: 165)
        case .smart(.cleanURL, _): size = NSSize(width: 492, height: 216)
        case .smart(.image, _): size = NSSize(width: 540, height: 425)
        default: size = NSSize(width: 492, height: 316)
        }
        window.contentMinSize = NSSize(width: 440, height: min(size.height, 225))
        window.setContentSize(size)
        window.route = { [weak self] event in
            guard let self, event.type == .keyDown, !text.hasMarkedText() else { return false }
            if event.keyCode == 53 {
                close()
                return true
            }
            if [36, 76].contains(event.keyCode), event.modifierFlags.keyMods == [.command] {
                if !event.isARepeat { (action.readingCode ? copy : paste).performClick(nil) }
                return true
            }
            if event.keyCode == 6, event.modifierFlags.contains(.command) && action.editing {
                if event.modifierFlags.contains(.shift) { text.undoManager?.redo() } else { text.undoManager?.undo() }
                return true
            }
            return false
        }
        refreshLanguage()
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    func refreshLanguage() {
        window.title = action.title
        if let stack = window.contentView as? NSStackView {
            let direction: NSUserInterfaceLayoutDirection = Language.rtl ? .rightToLeft : .leftToRight
            stack.userInterfaceLayoutDirection = direction
            stack.alignment = Language.rtl ? .centerX : .leading
            note.alignment = Language.rtl ? .right : .natural
            for view in stack.arrangedSubviews { view.userInterfaceLayoutDirection = direction }
        }
        for view in [choices, text, picture] as [NSView] { view.setAccessibilityLabel(action.title) }
        cancel.title = tr("cancel")
        paste.title = tr("paste") + "  ⌘↩"
        copy.title = tr("copy") + (action.readingCode ? "  ⌘↩" : "")
        save.title = tr("action.saveAs")
        convert.title = tr("image.apply")
        format.setAccessibilityLabel(tr("image.format"))
        edge.setAccessibilityLabel(tr("image.edge"))
        edge.toolTip = tr("image.edge")
        quality.setAccessibilityLabel(tr("image.quality"))
        quality.toolTip = tr("image.quality")
        if let problem {
            note.stringValue = problem.localizedDescription
        } else if loading {
            note.stringValue = action.readingCode ? tr("reading.qr.code") : tr("updating.results")
        } else if let image = result?.image {
            let exceeds = image.bytes.count > preferences.itemSize * mebibyte
            note.stringValue = image.description + (exceeds ? "\n" + tr("image.saveOnly") : "")
        } else if let hint = result?.note {
            note.stringValue = hint
        } else if action.converting {
            note.stringValue = tr("image.warning")
        } else if action.editing {
            note.stringValue = tr("edit.plain.warning")
        } else if action.readingCode {
            note.stringValue =
                values.isEmpty ? tr("no.qr.code.found") : (values.count == 1 ? "QR" : tr("choose.a.code.to.copy"))
        } else {
            note.stringValue = tr("action.preview")
        }
        if let source = result?.source {
            previous.stringValue = tr("link.before", source)
            previous.toolTip = source
            previous.setAccessibilityLabel(previous.stringValue)
            previous.isHidden = false
        }
    }

    func show(_ body: Payload, prefs: Preferences, queue: DispatchQueue? = nil) {
        content = body
        preferences = prefs
        self.queue = queue
        let size = CGFloat(14 + prefs.fontStep)
        text.font =
            prefs.monoPreview == true
            ? .monospacedSystemFont(ofSize: size, weight: .regular) : .systemFont(ofSize: size)
        if case .smart(.image, let index) = action {
            loading = false
            convert.isEnabled = true
            refreshLanguage()
            previewSource(body, index: index, prefs: prefs, queue: queue)
        } else {
            render(recipe: nil)
        }
    }

    /// Show the unmodified first frame. Encoding starts only after the user
    /// has seen the animation and JPEG warnings and chosen Convert.
    private func previewSource(_ body: Payload, index: Int, prefs: Preferences, queue: DispatchQueue?) {
        guard body.items.indices.contains(index) else {
            fail(Issue.missing)
            return
        }
        let worker = Task.detached(priority: .userInitiated) { () throws -> (CGImage, Media.Input) in
            @Sendable func decode() throws -> (CGImage, Media.Input) {
                try Task.checkCancellation()
                let object = Payload(
                    [body.items[index]], source: body.source(at: index), concealed: body.concealed, remote: body.remote)
                var p = prefs
                p.thumbnails = true
                guard let stamp = Media.Input(object, prefs: p), let bytes = Media.image(object, prefs: p),
                    stamp.isCurrent, let image = Media.scaled(bytes, pixels: 720)
                else { throw Issue.read }
                return (image, stamp)
            }
            if let queue { return try queue.sync(execute: decode) }
            return try decode()
        }
        previewTask = Task { [weak self] in
            let outcome = await withTaskCancellationHandler(
                operation: { await worker.result }, onCancel: { worker.cancel() })
            guard let self, !Task.isCancelled else { return }
            previewTask = nil
            do {
                let (image, stamp) = try outcome.get()
                guard stamp.isCurrent else { throw Issue.fileChanged }
                originalStamp = stamp
                original = NSImage(cgImage: image, size: .zero)
                if result == nil && task == nil { picture.image = original }
            } catch {
                if result == nil && task == nil { fail(error) }
            }
        }
    }

    @objc private func recipeChanged() {
        task?.cancel()
        task = nil
        loading = false
        problem = nil
        result = nil
        picture.image = original
        picture.isHidden = false
        scroll.isHidden = true
        save.isHidden = true
        paste.isEnabled = false
        copy.isEnabled = false
        convert.isEnabled = content != nil
        quality.isHidden = format.titleOfSelectedItem != ImageFormat.jpeg.rawValue
        qualityLabel.isHidden = quality.isHidden
        refreshLanguage()
    }
    @objc private func convertImage() {
        guard let format = ImageFormat(rawValue: format.titleOfSelectedItem ?? ""),
            let edge = Int(edge.stringValue), (1...8192).contains(edge),
            let quality = Int(quality.isHidden ? "82" : quality.stringValue), (1...100).contains(quality)
        else {
            fail(Issue.xml(tr("image.range")))
            return
        }
        render(recipe: ImageRecipe(format: format, edge: edge, quality: quality))
    }
    func render(recipe: ImageRecipe?, keyboard: TextLayout.Keyboard = .mac) {
        guard let body = content else { return }
        task?.cancel()
        let operation = self.action
        let prefs = preferences
        let queue = self.queue
        let stamp = originalStamp
        loading = true
        problem = nil
        convert.isEnabled = false
        copy.isEnabled = false
        paste.isEnabled = false
        save.isHidden = true
        refreshLanguage()
        let worker = Task.detached(priority: .userInitiated) {
            () throws -> (SmartAction.Output, [String], [SyntaxPreview.Token], CGImage?) in
            @Sendable func run() throws -> (SmartAction.Output, [String]) {
                try Task.checkCancellation()
                if case .smart(let command, let i) = operation {
                    guard stamp?.isCurrent != false else { throw Issue.fileChanged }
                    let value = try command.apply(body, index: i, prefs: prefs, recipe: recipe, keyboard: keyboard)
                    guard stamp?.isCurrent != false else { throw Issue.fileChanged }
                    return (value, [])
                }
                var input: Media.Input?
                if case .qr(let index) = operation, body.items.indices.contains(index) {
                    var p = prefs
                    p.thumbnails = true
                    input = Media.Input(
                        Payload([body.items[index]], source: body.source(at: index), remote: body.remote), prefs: p)
                    guard input != nil else { throw Issue.unavailableFile }
                }
                let choices = try operation.values(body, prefs: prefs)
                var output = SmartAction.Output(text: choices.first ?? "")
                output.stamp = input
                return (output, choices)
            }
            let (output, choices): (SmartAction.Output, [String])
            // Text actions must stay usable while Vision is busy.
            let usesImages: Bool
            switch operation {
            case .qr, .smart(.image, _), .smart(.qr, _): usesImages = true
            case .smart(.preview, let index):
                usesImages =
                    body.items.indices.contains(index)
                    && body.items[index].contains { BoardType($0.type).kind == .image }
            default: usesImages = false
            }
            if let queue, usesImages {
                (output, choices) = try queue.sync(execute: run)
            } else {
                (output, choices) = try run()
            }
            try Task.checkCancellation()
            let preview =
                try output.preview
                ?? output.image.map { value in
                    guard let image = Media.scaled(value.bytes, pixels: 720) else { throw Issue.read }
                    return image
                }
            let spans = !operation.editing && prefs.syntaxColors != false ? try SyntaxPreview.tokens(output.text) : []
            return (output, choices, spans, preview)
        }
        task = Task { [weak self] in
            let outcome = await withTaskCancellationHandler(
                operation: { await worker.result }, onCancel: { worker.cancel() })
            guard let self, !Task.isCancelled else { return }
            task = nil
            loading = false
            convert.isEnabled = true
            do {
                let (output, strings, spans, preview) = try outcome.get()
                guard output.stamp?.isCurrent != false else { throw Issue.fileChanged }
                result = output
                // A preview of one object needs no other group members.
                if case .smart(.preview, _) = action { content = nil }
                values = strings
                if let preview {
                    picture.image = NSImage(cgImage: preview, size: .zero)
                    picture.isHidden = false
                    scroll.isHidden = true
                    save.isHidden = output.original != nil
                } else {
                    text.string = action.editing ? output.text : output.text.shortened(160_000)
                    text.baseWritingDirection = .natural
                    text.alignment = action.editing && Language.rtl ? .right : .natural
                    if text.string.utf8.count < output.text.utf8.count { result?.note = tr("action.excerpt") }
                    text.scrollToBeginningOfDocument(nil)
                    SyntaxPreview.paint(spans, in: text)
                    if case .smart(.color, _) = action, let color = Swatch.parse(output.text, prefs: prefs) {
                        swatch.image = NSImage(size: NSSize(width: 26, height: 20), flipped: false) { rect in
                            color.setFill()
                            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
                            return true
                        }
                        swatch.isHidden = false
                        swatch.setAccessibilityLabel(output.text)
                    }
                    if action.readingCode {
                        for i in strings.indices { choices.addItem(withTitle: "QR \(i+1)") }
                        choices.isHidden = values.count < 2
                    } else if output.keyboards.count > 1 {
                        choices.removeAllItems()
                        choices.addItems(withTitles: output.keyboards.map(\.rawValue))
                        choices.selectItem(withTitle: keyboard.rawValue)
                        choices.isHidden = false
                    }
                    window.makeFirstResponder(text)
                }
                copy.isEnabled =
                    output.original != nil || !output.text.isEmpty
                    || (output.image.map { $0.bytes.count <= prefs.itemSize * mebibyte } == true)
                paste.isEnabled = !action.readingCode && copy.isEnabled
                refreshLanguage()
            } catch { fail(error) }
        }
    }
    func fail(_ error: Error) {
        loading = false
        problem = (error as? Issue) ?? .read
        refreshLanguage()
    }
    @objc private func selectChoice() {
        if case .smart(.layout, _) = action,
            let keyboard = TextLayout.Keyboard(rawValue: choices.titleOfSelectedItem ?? "")
        {
            render(recipe: nil, keyboard: keyboard)
        } else if values.indices.contains(choices.indexOfSelectedItem) {
            text.string = values[choices.indexOfSelectedItem]
            result?.text = text.string
        }
    }
    @objc private func copyText() { submit(copyOnly: true) }
    @objc private func pasteText() { submit(copyOnly: false) }

    func submit(copyOnly: Bool) {
        guard ready, let accept, let result else { return }
        do {
            guard result.stamp?.isCurrent != false else { throw Issue.fileChanged }
            let value =
                result.original ?? result.image?.payload ?? Payload(text: action.editing ? text.string : result.text)
            try accept(value, copyOnly)
            submitted = true
            close()
        } catch { fail(error) }
    }

    @objc private func saveImage() {
        guard let image = result?.image, !loading else { return }
        let dialog = NSSavePanel()
        dialog.nameFieldStringValue = "Clips." + image.format.fileExtension
        if let type = UTType(image.format.type) { dialog.allowedContentTypes = [type] }
        dialog.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = dialog.url, let self, self.window.isVisible else { return }
            self.saveResult(to: url)
        }
    }

    func saveResult(to url: URL) {
        guard url.isFileURL, let result, result.original == nil, let image = result.image, !loading else { return }
        let stamp = result.stamp
        loading = true
        problem = nil
        save.isEnabled = false
        let canCopy = ready
        copy.isEnabled = false
        paste.isEnabled = false
        for control in [format, edge, quality, convert] as [NSControl] { control.isEnabled = false }
        refreshLanguage()
        let worker = Task.detached(priority: .utility) {
            guard stamp?.isCurrent != false else { throw Issue.fileChanged }
            guard stamp?.includes(url) != true else { throw Issue.xml(tr("image.chooseOther")) }
            try Task.checkCancellation()
            do { try image.bytes.write(to: url, options: .atomic) } catch { throw Issue.fileWrite }
        }
        task = Task { [weak self] in
            let outcome = await withTaskCancellationHandler(
                operation: { await worker.result }, onCancel: { worker.cancel() })
            guard let self, !Task.isCancelled else { return }
            task = nil
            switch outcome {
            case .success:
                submitted = true
                close()
            case .failure(let error):
                save.isEnabled = true
                copy.isEnabled = canCopy
                paste.isEnabled = canCopy
                for control in [format, edge, quality, convert] as [NSControl] { control.isEnabled = true }
                fail(error)
            }
        }
    }
    func abort() {
        submitted = true
        close()
    }
    @objc func close() { window.close() }
    func windowWillClose(_ notification: Notification) {
        task?.cancel()
        task = nil
        previewTask?.cancel()
        previewTask = nil
        original = nil
        originalStamp = nil
        values = []
        text.string = ""
        text.undoManager?.removeAllActions()
        picture.image = nil
        previous.stringValue = ""
        previous.toolTip = nil
        previous.setAccessibilityLabel(nil)
        swatch.image = nil
        swatch.setAccessibilityLabel(nil)
        result = nil
        copy.isEnabled = false
        paste.isEnabled = false
        content = nil
        accept = nil
        dismissed?(submitted)
        dismissed = nil
    }
}

extension CopyPanel: NSTextFieldDelegate {
    func controlTextDidChange(_ obj: Notification) { recipeChanged() }
}
