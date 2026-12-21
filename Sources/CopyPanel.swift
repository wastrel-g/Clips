import AppKit
import Vision

enum CopyAction: Sendable {
    case edit
    case qr(Int)
    var editing: Bool {
        if case .edit = self { return true }
        return false
    }
    var title: String {
        editing ? tr("edit.before.pasting") : tr("read.qr.code")
    }

    nonisolated func values(_ body: Payload, prefs: Preferences) throws -> [String] {
        guard !body.concealed, !prefs.excludes(body.source), !(prefs.excludeRemote && body.remote) else {
            throw Issue.privacy
        }
        switch self {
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
    private let choices = NSPopUpButton()
    private let copy = NSButton()
    private let paste = NSButton()
    private let cancel = NSButton()
    let text = NSTextView()
    private var values: [String] = []
    private var task: Task<Void, Never>?
    private let action: CopyAction
    var accept: ((String, Bool) throws -> Void)?
    var dismissed: (() -> Void)?
    var ready: Bool { copy.isEnabled }
    private var problem: Issue?
    private var failed = false
    private var loading = true

    init(_ action: CopyAction) {
        self.action = action
        super.init()
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.hidesOnDeactivate = false
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        text.isRichText = false
        text.isEditable = action.editing
        text.isAutomaticLinkDetectionEnabled = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainerInset = NSSize(width: 8, height: 8)
        text.textContainer?.widthTracksTextView = true
        text.font = .systemFont(ofSize: 14)
        scroll.documentView = text
        choices.setAccessibilityLabel(action.title)
        choices.target = self
        choices.action = #selector(selectCode)
        choices.isHidden = true
        copy.isEnabled = false
        paste.isEnabled = false
        paste.isHidden = !action.editing
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: 12)
        for (button, selector) in [
            (copy, #selector(copyText)), (paste, #selector(pasteText)), (cancel, #selector(close)),
        ] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = selector
        }
        cancel.keyEquivalent = "\u{1B}"
        let buttons = NSStackView(views: [cancel, NSView(), copy, paste])
        let content = NSStackView(views: [note, choices, scroll, buttons])
        content.orientation = .vertical
        content.alignment = .leading
        content.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
        window.contentView = content
        for view in [note, scroll, buttons] as [NSView] {
            view.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -32).isActive = true
        }
        window.contentMinSize = NSSize(width: 440, height: 225)
        window.setContentSize(NSSize(width: 458, height: 285))
        window.route = { [weak self] event in
            guard let self, event.type == .keyDown, !text.hasMarkedText() else { return false }
            if event.keyCode == 53 {
                close()
                return true
            }
            if [36, 76].contains(event.keyCode), event.modifierFlags.keyMods == [.command] {
                if !event.isARepeat { (action.editing ? paste : copy).performClick(nil) }
                return true
            }
            if event.keyCode == 6, event.modifierFlags.contains(.command) {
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
        choices.setAccessibilityLabel(action.title)
        text.setAccessibilityLabel(action.title)
        cancel.title = tr("cancel")
        paste.title = tr("paste") + "  ⌘↩"
        copy.title = tr("copy") + (action.editing ? "" : "  ⌘↩")
        if let problem {
            note.stringValue = problem.localizedDescription
        } else if failed {
            note.stringValue = tr("could.not.read.the.image")
        } else if action.editing {
            note.stringValue = tr("edit.plain.warning")
        } else if loading {
            note.stringValue = tr("reading.qr.code")
        } else {
            note.stringValue =
                values.isEmpty ? tr("no.qr.code.found") : (values.count == 1 ? "QR" : tr("choose.a.code.to.copy"))
        }
    }

    func show(_ body: Payload, prefs: Preferences) {
        let operation = self.action
        let worker = Task.detached(priority: .userInitiated) { try operation.values(body, prefs: prefs) }
        task = Task { [weak self] in
            let result = await withTaskCancellationHandler(
                operation: { await worker.result }, onCancel: { worker.cancel() })
            guard let self, !Task.isCancelled else { return }
            task = nil
            loading = false
            switch result {
            case .success(let strings):
                values = strings
                if let first = values.first {
                    text.string = first
                    for i in strings.indices { choices.addItem(withTitle: "QR \(i+1)") }
                    choices.isHidden = values.count < 2
                    copy.isEnabled = true
                    paste.isEnabled = action.editing
                    window.makeFirstResponder(text)
                }
            case .failure(let error): fail(error)
            }
            refreshLanguage()
        }
        refreshLanguage()
    }

    func fail(_ error: Error) {
        failed = true
        problem = error as? Issue
        refreshLanguage()
    }
    @objc private func selectCode() {
        if values.indices.contains(choices.indexOfSelectedItem) { text.string = values[choices.indexOfSelectedItem] }
    }
    @objc private func copyText() { submit(copyOnly: true) }
    @objc private func pasteText() { submit(copyOnly: false) }
    func submit(copyOnly: Bool) {
        guard ready, let accept else { return }
        do {
            try accept(text.string, copyOnly)
            close()
        } catch { fail(error) }
    }
    @objc func close() { window.close() }
    func windowWillClose(_ notification: Notification) {
        task?.cancel()
        task = nil
        values = []
        text.string = ""
        text.undoManager?.removeAllActions()
        accept = nil
        dismissed?()
    }
}
