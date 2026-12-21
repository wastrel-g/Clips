import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class EditorState: ObservableObject {
    @Published var folderID: UUID?
    @Published var itemID: UUID? {
        didSet {
            if itemID != oldValue {
                textView = nil
                updateDiagnostic()
            }
        }
    }
    @Published var query = "" {
        didSet {
            if oldValue != query { synchronizeSelection() }
        }
    }
    @Published var error: String?
    @Published var progress: String?
    @Published private(set) var diagnostic: String?
    private var parsing: Task<Void, Never>?
    private var transfer: Task<Void, Never>?
    private(set) var problemRange: NSRange?
    private func synchronizeSelection() {
        let visible = visibleSnippets
        if !visible.contains(where: { $0.id == itemID }) { itemID = visible.first?.id }
    }
    weak var textView: NSTextView?
    let requestNameFocus = PassthroughSubject<UUID, Never>()
    private var folderObservation: AnyCancellable?
    let session: Session
    init(_ session: Session) {
        self.session = session
        folderID = session.folders.first?.id
        itemID = session.folders.first?.snippets.first?.id
        updateDiagnostic()
        folderObservation = session.$folders.map { $0.first?.id }.removeDuplicates()
            .receive(on: DispatchQueue.main).sink { [weak self] id in
                guard let self, self.folder == nil else { return }
                self.select(id)
            }
    }
    var folder: Folder? { session.folders.first { $0.id == folderID } }
    private func path(_ folder: Folder) -> String {
        guard folder.parentID != nil else { return folder.displayName }
        return FolderTree(session.folders).paths[folder.id] ?? folder.displayName
    }
    var item: Snippet? {
        guard let folder, let selected = folder.snippets.first(where: { $0.id == itemID }),
            query.isEmpty
                || selected.matches(
                    SearchWords(query).outside(path(folder)), index: session.snippetIndex[selected.id])
        else { return nil }
        return selected
    }
    var visibleSnippets: [Snippet] {
        guard let folder else { return [] }
        let q = SearchWords(query)
        if q.parts.isEmpty { return folder.snippets }
        let needs = q.outside(path(folder))
        if needs.isEmpty { return folder.snippets }
        return folder.snippets.filter { $0.matches(needs, index: session.snippetIndex[$0.id]) }
    }
    func select(_ id: UUID?) {
        guard id != folderID else { return }
        folderID = id
        query = ""
        itemID = folder?.snippets.first?.id
    }
    func appendFolder(under parent: UUID? = nil) {
        var next = session.folders
        let folder = Folder(name: tr("new.folder"), parentID: parent)
        next.append(folder)
        guard FolderTree(next).ordered.count == next.count else {
            error = Issue.tooLarge.localizedDescription
            return
        }
        session.updateFolders(next)
        select(folder.id)
        itemID = nil
        requestNameFocus.send(folder.id)
    }
    func appendSnippet() {
        if folder == nil { appendFolder() }
        guard let id = folderID else { return }
        let snippet = Snippet(name: tr("new.snippet"))
        changeFolder(id) { $0.snippets.append(snippet) }
        query = ""
        itemID = snippet.id
        requestNameFocus.send(snippet.id)
    }
    func changeFolder(_ id: UUID, delay: Bool = false, change: (inout Folder) -> Void) {
        var next = session.folders
        guard let idx = next.firstIndex(where: { $0.id == id }) else { return }
        change(&next[idx])
        session.updateFolders(next, delay: delay)
        if id == folderID && !query.isEmpty && itemID != nil && item == nil { synchronizeSelection() }
    }
    func changeItem(_ id: UUID, delay: Bool = false, change: (inout Snippet) -> Void) {
        guard let f = folderID, query.isEmpty || visibleSnippets.contains(where: { $0.id == id }) else { return }
        let editing = itemID == id
        guard let i = session.folders.firstIndex(where: { $0.id == f }),
            let j = session.folders[i].snippets.firstIndex(where: { $0.id == id })
        else { return }
        var entry = session.folders[i].snippets[j]
        change(&entry)
        if editing, !query.isEmpty,
            !entry.matches(SearchWords(query).outside(path(session.folders[i])), index: nil)
        {
            query = ""
            itemID = id
        }
        if delay {
            session.editSnippet(entry, folder: i, at: j)
        } else {
            changeFolder(f) { $0.snippets[j] = entry }
        }
        if editing { updateDiagnostic() }
    }
    func duplicate(_ id: UUID) {
        guard let folder, let idx = folder.snippets.firstIndex(where: { $0.id == id }) else { return }
        var copy = folder.snippets[idx]
        copy.id = UUID()
        copy.shortcut = nil
        copy.name += tr("duplicate.suffix")
        changeFolder(folder.id) { $0.snippets.insert(copy, at: idx + 1) }
        query = ""
        itemID = copy.id
    }
    func move(_ id: UUID, to destination: UUID) {
        var next = session.folders
        guard let destinationIndex = next.firstIndex(where: { $0.id == destination }),
            let source = next.firstIndex(where: { $0.snippets.contains { $0.id == id } }),
            source != destinationIndex,
            let idx = next[source].snippets.firstIndex(where: { $0.id == id })
        else { return }
        let moved = next[source].snippets.remove(at: idx)
        next[destinationIndex].snippets.append(moved)
        session.updateFolders(next)
        select(destination)
        itemID = moved.id
        query = ""
    }
    func moveFolder(_ id: UUID, under destination: UUID?) {
        do { session.updateFolders(try FolderTree.moving(id, under: destination, in: session.folders)) } catch {
            self.error = error.localizedDescription
        }
    }

    func sortFolders() {
        let sorted = session.folders.sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        session.updateFolders(FolderTree(sorted).ordered)
    }

    func removeFolder(_ id: UUID, moveTo target: UUID? = nil) {
        do {
            let next = try FolderTree.removing(id, in: session.folders, moveTo: target)
            session.updateFolders(next)
            if folder == nil { select(target ?? next.first?.id) }
        } catch { self.error = error.localizedDescription }
    }
    func removeItem(_ id: UUID) {
        guard let folder else { return }
        let deleting = itemID == id
        changeFolder(folder.id) { $0.snippets.removeAll { $0.id == id } }
        if deleting { itemID = visibleSnippets.first?.id }
    }
    func askRemoval(folder: Folder? = nil, item: Snippet? = nil) {
        guard let name = folder?.displayName ?? item?.name else { return }
        let alert = NSAlert()
        alert.messageText = tr("deleting", name.shortened(60))
        alert.informativeText = tr("delete.irreversible")
        let destination = NSPopUpButton()
        var choices = [Folder]()
        if let folder {
            let tree = FolderTree(session.folders)
            let affected = tree.descendants(of: folder.id)
            let items = tree.ordered.filter { affected.contains($0.id) }.reduce(0) { $0 + $1.snippets.count }
            if items > 0 || affected.count > 1 {
                alert.informativeText = tr("folders.delete.effects", affected.count, items)
                choices = tree.ordered.filter { !affected.contains($0.id) }
                if !choices.isEmpty {
                    for choice in choices {
                        destination.menu?.addItem(
                            withTitle: tree.paths[choice.id] ?? choice.displayName, action: nil, keyEquivalent: "")
                    }
                    destination.selectItem(at: 0)
                    destination.setAccessibilityLabel(tr("move.to"))
                    destination.frame = NSRect(x: 0, y: 0, width: 270, height: 28)
                    alert.accessoryView = destination
                }
            }
        }
        alert.addButton(withTitle: tr("cancel")).keyEquivalent = "\u{1B}"
        alert.addButton(withTitle: tr("delete")).hasDestructiveAction = true
        if !choices.isEmpty { alert.addButton(withTitle: tr("folders.move.contents")) }
        let answer = alert.runModal()
        if answer == .alertThirdButtonReturn, let folder, choices.indices.contains(destination.indexOfSelectedItem) {
            removeFolder(folder.id, moveTo: choices[destination.indexOfSelectedItem].id)
            return
        }
        guard answer == .alertSecondButtonReturn else { return }
        if let folder { removeFolder(folder.id) }
        if let item { removeItem(item.id) }
    }

    func insertToken(_ key: String) {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
        textView.insertText("{{" + key + "}}", replacementRange: textView.selectedRange())
    }

    func updateDiagnostic() {
        parsing?.cancel()
        diagnostic = nil
        problemRange = nil
        guard let item, item.macros else { return }
        parsing = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }
            let info = await Task.detached(priority: .utility) { () -> (String?, NSRange?) in
                do {
                    let plan = try Template.Plan(item.text)
                    if let warning = plan.warning { return (warning, plan.problemRange) }
                    var sample = Template()
                    sample.clipboard = { tr("example") }
                    sample.history = { tr("entry", $0) }
                    _ = try sample.render(plan)
                    return (nil, nil)
                } catch { return (error.localizedDescription, nil) }
            }.value
            guard let self, !Task.isCancelled, self.itemID == item.id else { return }
            self.diagnostic = info.0
            self.problemRange = info.1
        }
    }
    func previewTemplate() {
        guard let item else { return }
        var sample = Template()
        sample.clipboard = { tr("example") }
        sample.history = { tr("entry", $0) }
        do {
            let alert = NSAlert()
            alert.messageText = tr("preview.with.sample.data")
            alert.informativeText = try sample.render(item.text).text.clipped(1800)
            alert.runModal()
        } catch { self.error = error.localizedDescription }
    }

    private func background<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let work = Task.detached(priority: .userInitiated, operation: operation)
        let output = try await withTaskCancellationHandler(
            operation: { try await work.value }, onCancel: { work.cancel() })
        try Task.checkCancellation()
        return output
    }
    private func run(_ title: String, _ operation: @escaping @MainActor () async throws -> Void) {
        guard transfer == nil, !session.transferring else { return }
        session.xmlBusy = true
        progress = title
        transfer = Task { [weak self] in
            guard let self else { return }
            defer {
                session.xmlBusy = false
                progress = nil
                transfer = nil
            }
            do { try await operation() } catch is CancellationError {} catch {
                self.error = (error as? Issue ?? .storage).localizedDescription
            }
        }
    }
    func cancel() { transfer?.cancel() }

    func importXML() {
        guard !session.readOnly else { return }
        let dialog = NSOpenPanel()
        dialog.allowedContentTypes = [.xml]
        dialog.allowsMultipleSelection = true
        dialog.prompt = tr("import")
        dialog.message = tr("choose.a.single.xml.file.or")
        guard dialog.runModal() == .OK else { return }
        let urls = dialog.urls
        run(tr("checking.xml")) { [self] in
            var loaded = try await background { try SnippetXML.read(urls) }
            if loaded.contains(where: {
                $0.shortcut != nil || $0.snippets.contains(where: { $0.macros || $0.shortcut != nil })
            }) {
                let question = NSAlert()
                question.messageText = tr("imported.substitutions.and.shortcuts")
                question.informativeText = tr("substitutions.may.read.the.clipboard.and")
                question.addButton(withTitle: tr("text.only"))
                question.addButton(withTitle: tr("enable"))
                question.addButton(withTitle: tr("cancel")).keyEquivalent = "\u{1B}"
                let answer = question.runModal()
                if answer == .alertFirstButtonReturn {
                    for i in loaded.indices {
                        loaded[i].shortcut = nil
                        for j in loaded[i].snippets.indices {
                            loaded[i].snippets[j].macros = false
                            loaded[i].snippets[j].shortcut = nil
                        }
                    }
                } else if answer != .alertSecondButtonReturn {
                    return
                }
            }
            let input = loaded
            let existing = session.folders
            let keys = session.prefs.shortcuts
            let plan = try await background { FolderMerge(existing: existing, incoming: input, shortcuts: keys) }
            let alert = NSAlert()
            alert.messageText = tr("import.folders")
            alert.informativeText = tr(
                "new.duplicates.same.name.with.changes", plan.added, plan.duplicates, plan.conflicts)
            alert.addButton(
                withTitle: plan.duplicates == 0
                    ? tr("add") : tr("skip.duplicates"))
            if plan.duplicates > 0 { alert.addButton(withTitle: tr("keep.copies")) }
            let cancel = alert.addButton(withTitle: tr("cancel"))
            cancel.keyEquivalent = "\u{1B}"
            let result = alert.runModal()
            guard result == .alertFirstButtonReturn || (result == .alertSecondButtonReturn && plan.duplicates > 0)
            else { return }
            let copies = result == .alertSecondButtonReturn
            let merge = try await background {
                let choice =
                    copies
                    ? FolderMerge(existing: existing, incoming: input, shortcuts: keys, keepDuplicates: true) : plan
                try choice.validate()
                return choice
            }
            if !merge.omitted.isEmpty {
                let note = NSAlert()
                note.messageText = tr("conflicting.shortcuts.will.be.skipped")
                note.informativeText =
                    merge.omitted.prefix(12).joined(separator: "\n") + (merge.omitted.count > 12 ? "\n…" : "")
                note.addButton(withTitle: tr("continue"))
                note.addButton(withTitle: tr("cancel")).keyEquivalent = "\u{1B}"
                guard note.runModal() == .alertFirstButtonReturn else { return }
            }
            try Task.checkCancellation()
            guard session.folders == existing, session.prefs.shortcuts == keys else { throw Issue.changed }
            session.updateFolders(merge.folders)
            if let first = merge.folders.dropFirst(existing.count).first { select(first.id) }
        }
    }

    func exportXML(compatible: Bool = false) {
        let snapshot = session.folders
        run(tr("preparing.xml")) { [self] in
            let parts = try await background { try SnippetXML.encodeParts(snapshot, compatible: compatible) }
            let destination: URL
            let notice = tr("xml.contains.all.snippets.in.plain")
            if parts.count == 1 {
                let dialog = NSSavePanel()
                dialog.allowedContentTypes = [.xml]
                dialog.nameFieldStringValue = "Snippets.xml"
                dialog.message = notice
                guard dialog.runModal() == .OK, let url = dialog.url else { return }
                destination = url
            } else {
                let dialog = NSOpenPanel()
                dialog.canChooseDirectories = true
                dialog.canChooseFiles = false
                dialog.prompt = tr("save")
                dialog.message =
                    tr("export.multiple.files", parts.count) + notice
                guard dialog.runModal() == .OK, let url = dialog.url else { return }
                destination = url.appendingPathComponent("Snippets-" + UUID().uuidString.prefix(8), isDirectory: true)
            }
            try await background { try SnippetXML.write(parts, to: destination) }
            if parts.count > 1 { NSWorkspace.shared.activateFileViewerSelecting([destination]) }
        }
    }
}

private struct SnippetText: NSViewRepresentable {
    let editor: EditorState
    let item: Snippet
    func makeCoordinator() -> Coordinator { Coordinator(editor, item.id) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        if let text = scroll.documentView as? NSTextView {
            text.string = item.text
            text.font = .systemFont(ofSize: 14)
            text.textColor = .textColor
            text.textContainerInset = NSSize(width: 13, height: 14)
            text.isRichText = false
            text.importsGraphics = false
            text.allowsUndo = true
            text.isAutomaticQuoteSubstitutionEnabled = false
            text.isAutomaticDashSubstitutionEnabled = false
            text.isAutomaticTextReplacementEnabled = false
            text.isAutomaticSpellingCorrectionEnabled = false
            text.drawsBackground = false
            text.setAccessibilityLabel(tr("snippet.text"))
            text.delegate = context.coordinator
            editor.textView = text
        }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView else { return }
        text.setAccessibilityLabel(tr("snippet.text"))
        if text.string != item.text, !text.hasMarkedText() { text.string = item.text }
        if let layout = text.layoutManager {
            layout.removeTemporaryAttribute(
                .underlineStyle, forCharacterRange: NSRange(location: 0, length: text.string.utf16.count))
            if let range = editor.problemRange, NSMaxRange(range) <= text.string.utf16.count {
                layout.addTemporaryAttribute(
                    .underlineStyle, value: NSUnderlineStyle.single.rawValue, forCharacterRange: range)
            }
        }
        editor.textView = text
    }
    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        weak var editor: EditorState?
        let id: UUID
        init(_ editor: EditorState, _ id: UUID) {
            self.editor = editor
            self.id = id
        }
        func textDidChange(_ notification: Notification) {
            guard let text = notification.object as? NSTextView else { return }
            editor?.changeItem(id, delay: true) { $0.text = text.string }
        }
        func textView(
            _ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?
        ) -> Bool {
            guard let replacementString else { return true }
            guard affectedCharRange.location != NSNotFound, NSMaxRange(affectedCharRange) <= textView.string.utf16.count
            else { return false }
            let updated = (textView.string as NSString).replacingCharacters(
                in: affectedCharRange, with: replacementString)
            if updated.utf8.count > mebibyte {
                editor?.error = Issue.tooLarge.localizedDescription
                return false
            }
            return true
        }
    }
}

@MainActor
final class EditorWindow {
    let state: EditorState
    let window: NSWindow
    init(_ session: Session) {
        state = EditorState(session)
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 896, height: 520),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 760, height: 370)
        window.title = tr("snippets")
        let host = NSHostingView(rootView: EditorView(session: session, editor: state))
        host.sizingOptions = []
        window.contentView = host
        window.center()
        if !session.demo { window.setFrameAutosaveName("ClipsEditorWindow") }
    }
    func show() {
        window.title = tr("snippets")
        if !state.session.demo { NSApp.bringClipsForward() }
        window.makeKeyAndOrderFront(nil)
    }
}

private struct EditorView: View {
    @ObservedObject var session: Session
    @ObservedObject var editor: EditorState
    @LocalState private var shortcutEditor: UUID?
    @FocusState private var nameFocus: UUID?
    var body: some View {
        VStack(spacing: 0) {
            if session.snippetError {
                HStack {
                    Label(
                        tr("unsaved.changes"), systemImage: "exclamationmark.triangle")
                    Spacer()
                    Button(tr("retry")) { session.saveFolders() }
                }.padding(9)
                Divider()
            }
            if session.folders.isEmpty {
                VStack(spacing: 16) {
                    Text(tr("no.snippets")).font(.title2.weight(.semibold))
                    HStack(spacing: 10) {
                        Button(tr("import.xml")) { editor.importXML() }
                        Button(tr("new.folder")) { editor.appendFolder() }
                            .keyboardShortcut("n", modifiers: [.command, .shift])
                        Button(tr("action.create.snippet")) { editor.appendSnippet() }
                            .keyboardShortcut("n", modifiers: .command)
                            .buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let folders = folderList.frame(minWidth: 182, idealWidth: 196, maxWidth: 280)
                let snippets = snippetList.frame(minWidth: 190, idealWidth: 235, maxWidth: 330)
                let content = detail.frame(minWidth: 348, maxWidth: .infinity, maxHeight: .infinity)
                // NSSplitView keeps the arranged panes in physical order.
                if Language.rtl {
                    HSplitView {
                        content
                        snippets
                        folders
                    }
                } else {
                    HSplitView {
                        folders
                        snippets
                        content
                    }
                }
            }
        }
        .onReceive(editor.requestNameFocus.receive(on: DispatchQueue.main)) { id in
            if (editor.itemID ?? editor.folderID) == id { nameFocus = id }
        }
        .disabled(session.transferring || editor.progress != nil || session.readOnly || session.installing)
        .overlay {
            if let message = editor.progress {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text(message)
                    Button(tr("action.cancel")) { editor.cancel() }.keyboardShortcut(.cancelAction)
                }.padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .task(id: session.prefs.language) { editor.updateDiagnostic() }
        .alert(
            tr("snippets"),
            isPresented: Binding(get: { editor.error != nil }, set: { if !$0 { editor.error = nil } })
        ) {
            Button("OK") { editor.error = nil }
        } message: {
            Text(editor.error ?? "")
        }
        .environment(\.locale, Language.locale)
        .environment(\.layoutDirection, Language.rtl ? .rightToLeft : .leftToRight)
    }
    private var folderList: some View {
        let tree = FolderTree(session.folders)
        return VStack(spacing: 0) {
            List(selection: Binding(get: { editor.folderID }, set: { id in if let id { editor.select(id) } })) {
                Section(tr("folders")) {
                    ForEach(tree.ordered) { folder in
                        Label(
                            tree.active.contains(folder.id) ? folder.displayName : folder.displayName + tr("off"),
                            systemImage: "folder"
                        )
                        .lineLimit(1).opacity(tree.active.contains(folder.id) ? 1 : 0.55)
                        .padding(.leading, CGFloat(min(5, tree.depths[folder.id] ?? 0)) * 12)
                        .help(tree.paths[folder.id] ?? folder.displayName)
                        .badge(folder.snippets.count)
                        .tag(folder.id)
                        .contextMenu { folderCommands(folder) }
                        .dropDestination(for: String.self) { payload, _ in
                            guard let s = payload.first, let id = UUID(uuidString: s),
                                session.folders.contains(where: { $0.snippets.contains(where: { $0.id == id }) })
                            else { return false }
                            editor.move(id, to: folder.id)
                            return true
                        }
                    }.onMove { from, to in
                        var next = tree.ordered
                        next.move(fromOffsets: from, toOffset: to)
                        session.updateFolders(next)
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .background(.regularMaterial)
            .onDeleteCommand { if let folder = editor.folder { editor.askRemoval(folder: folder) } }
            Divider()
            HStack(spacing: 5) {
                Button {
                    editor.appendFolder()
                } label: {
                    Label(tr("new.folder"), systemImage: "folder.badge.plus")
                }
                .fixedSize()
                .keyboardShortcut("n", modifiers: [.command, .shift])
                Spacer(minLength: 0)
                Menu {
                    Button(tr("import.xml")) { editor.importXML() }
                    Button(tr("export.xml")) { editor.exportXML() }.disabled(session.folders.isEmpty)
                    if session.folders.contains(where: { $0.parentID != nil }) {
                        Button(tr("folders.xml.flat")) { editor.exportXML(compatible: true) }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .menuStyle(.borderlessButton).fixedSize().help(tr("import.and.export"))
                .accessibilityLabel(tr("import.and.export"))
            }.buttonStyle(.borderless).padding(.horizontal, 12).frame(height: 38)
        }
    }

    @ViewBuilder private func folderCommands(_ folder: Folder) -> some View {
        let tree = FolderTree(session.folders)
        let excluded = tree.descendants(of: folder.id)
        Button(tr("folders.add.child")) { editor.appendFolder(under: folder.id) }
        let destinations = tree.ordered.filter { !excluded.contains($0.id) && $0.id != folder.parentID }
        if !destinations.isEmpty || folder.parentID != nil {
            Menu(tr("move.to")) {
                if folder.parentID != nil {
                    Button(tr("folders.root")) { editor.moveFolder(folder.id, under: nil) }
                }
                ForEach(destinations) { parent in
                    Button(tree.paths[parent.id] ?? parent.displayName) {
                        editor.moveFolder(folder.id, under: parent.id)
                    }
                }
            }
        }
        if tree.ordered.count > 1 { Button(tr("folders.sort")) { editor.sortFolders() } }
        Button(tr("rename.folder")) {
            editor.select(folder.id)
            editor.query = ""
            editor.itemID = nil
            editor.requestNameFocus.send(folder.id)
        }
        Button(tr("folder.settings")) {
            editor.select(folder.id)
            editor.query = ""
            editor.itemID = nil
        }
        Button(folder.enabled ? tr("disable") : tr("enable")) {
            editor.changeFolder(folder.id) { $0.enabled.toggle() }
        }
        Button(tr("delete.folder"), role: .destructive) { editor.askRemoval(folder: folder) }
    }
    private var snippetList: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(tr("search"), text: $editor.query).textFieldStyle(.plain)
                if !editor.query.isEmpty {
                    Button {
                        editor.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }.buttonStyle(.plain).accessibilityLabel(tr("clear.search"))
                }
                if let folder = editor.folder {
                    Button {
                        editor.query = ""
                        editor.itemID = nil
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .buttonStyle(.borderless).help(tr("folder.settings"))
                    .accessibilityLabel(tr("folder.settings"))
                    .contextMenu { folderCommands(folder) }
                }
            }.padding(.horizontal, 12).frame(height: 40)
            Divider()
            List(selection: $editor.itemID) {
                ForEach(editor.visibleSnippets) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.name.isEmpty ? tr("untitled") : item.name)
                                .fontWeight(.medium).lineLimit(1)
                            if !item.enabled {
                                Text(tr("snippet.off")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Text(
                            item.text.isEmpty
                                ? tr("empty")
                                : String(item.text.prefix(100).prefix { !$0.isNewline })
                        )
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(.vertical, 4).opacity(item.enabled ? 1 : 0.55)
                    .tag(item.id)
                    .contextMenu { snippetCommands(item) }
                    .draggable(item.id.uuidString)
                }.onMove { from, to in
                    guard let folder = editor.folder, editor.query.isEmpty else { return }
                    editor.changeFolder(folder.id) { $0.snippets.move(fromOffsets: from, toOffset: to) }
                }
            }
            .listStyle(.inset)
            .onDeleteCommand { if let item = editor.item { editor.askRemoval(item: item) } }
            .overlay {
                if editor.visibleSnippets.isEmpty {
                    Text(
                        editor.query.isEmpty
                            ? tr("no.snippets") : tr("no.results")
                    )
                    .foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                Button {
                    editor.appendSnippet()
                } label: {
                    Label(tr("new.snippet"), systemImage: "plus")
                }
                .keyboardShortcut("n", modifiers: .command)
                Spacer()
                if let item = editor.item {
                    Button {
                        editor.askRemoval(item: item)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel(tr("delete.snippet"))
                }
            }.buttonStyle(.borderless).padding(.horizontal, 12).frame(height: 38)
        }
    }
    @ViewBuilder private func snippetCommands(_ item: Snippet) -> some View {
        Button(tr("duplicate")) { editor.duplicate(item.id) }
        Button(item.enabled ? tr("disable") : tr("enable")) {
            editor.changeItem(item.id) { $0.enabled.toggle() }
        }
        if session.folders.count > 1 {
            Menu(tr("move.to")) {
                let tree = FolderTree(session.folders)
                ForEach(tree.ordered.filter { $0.id != editor.folderID }) { folder in
                    Button(tree.paths[folder.id] ?? folder.displayName) { editor.move(item.id, to: folder.id) }
                }
            }
        }
        Button(tr("delete"), role: .destructive) { editor.askRemoval(item: item) }
    }

    @ViewBuilder private var detail: some View {
        if let item = editor.item {
            VStack(spacing: 0) {
                HStack {
                    TextField(
                        tr("snippet.name"),
                        text: Binding(
                            get: { item.name },
                            set: { value in
                                editor.changeItem(item.id, delay: true) { $0.name = String(value.prefix(255)) }
                            })
                    )
                    .font(.title3.weight(.semibold)).textFieldStyle(.plain)
                    .focused($nameFocus, equals: item.id)
                    Toggle(
                        tr("snippet.enabled"),
                        isOn: Binding(
                            get: { item.enabled },
                            set: { value in
                                editor.changeItem(item.id) { $0.enabled = value }
                            })
                    ).toggleStyle(.switch).controlSize(.small).fixedSize()
                        .help(
                            tr("disabled.snippets.stay.out.of.menus"))
                }.padding(.horizontal, 18).frame(height: 49)
                Divider()
                if item.name.count >= 235 {
                    Text(tr("name.of.255", item.name.count)).font(
                        .caption
                    ).foregroundStyle(.secondary)
                }
                SnippetText(editor: editor, item: item)
                    .background(Color(nsColor: .textBackgroundColor))
                    .overlay(alignment: .topLeading) {
                        if item.text.isEmpty {
                            Text(tr("snippet.text")).foregroundStyle(.tertiary)
                                .padding(.top, 14).padding(.leading, 18).allowsHitTesting(false)
                        }
                    }
                    .id(item.id)
                if let note = editor.diagnostic {
                    Text(note).foregroundStyle(.orange).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14).padding(.vertical, 5)
                }
                if item.text.utf8.count >= mebibyte * 3 / 4 {
                    Text(
                        tr("bytes.left", mebibyte - item.text.utf8.count)
                    ).font(.caption).foregroundStyle(.secondary).padding(.vertical, 4)
                }
                Divider()
                HStack {
                    Toggle(
                        tr("substitutions"),
                        isOn: Binding(
                            get: { item.macros },
                            set: { value in
                                editor.changeItem(item.id) { $0.macros = value }
                            }))
                    Spacer()
                    Button {
                        shortcutEditor = item.id
                    } label: {
                        Image(
                            systemName: session.keyErrors[item.hotKeyID] == nil
                                ? "keyboard" : "exclamationmark.triangle")
                    }
                    .buttonStyle(.borderless)
                    .help(tr("keyboard.shortcut") + (item.shortcut.map { "  " + $0.label } ?? ""))
                    .accessibilityLabel(tr("keyboard.shortcut"))
                    .popover(
                        isPresented: Binding(
                            get: { shortcutEditor == item.id }, set: { shortcutEditor = $0 ? item.id : nil })
                    ) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(tr("keyboard.shortcut")).font(.headline)
                            ShortcutControl(session: session, id: item.hotKeyID, label: item.name).id(item.id)
                        }.padding().frame(width: 245)
                    }
                    if item.macros {
                        Button {
                            editor.previewTemplate()
                        } label: {
                            Image(systemName: "eye")
                        }
                        .accessibilityLabel(tr("preview.with.sample.data"))
                        .help(tr("preview.without.reading.the.clipboard"))
                        Menu {
                            ForEach(Template.examples, id: \.self) { token in
                                Button(verbatimToken(token)) { editor.insertToken(token) }
                            }
                            Divider()
                            Menu(tr("conversions")) {
                                ForEach(Template.filters, id: \.self) { filter in
                                    Button(filter) { editor.insertToken("clipboard|" + filter) }
                                }
                            }
                        } label: {
                            Label(tr("insert"), systemImage: "curlybraces")
                        }
                        .fixedSize()
                    } else {
                        Text(formatBytes(item.text.utf8.count))
                            .foregroundStyle(.secondary).monospacedDigit()
                            .help(
                                tr("bytes.left", mebibyte - item.text.utf8.count))
                    }
                }.padding(.horizontal, 14).frame(height: 38)
            }
        } else if !editor.query.isEmpty {
            Text(tr("select.a.matching.snippet")).foregroundStyle(.secondary)
        } else if let folder = editor.folder {
            Form {
                Section(tr("folder.settings")) {
                    TextField(
                        tr("name"),
                        text: Binding(
                            get: { folder.name },
                            set: { value in
                                editor.changeFolder(folder.id, delay: true) { $0.name = String(value.prefix(255)) }
                            })
                    )
                    .focused($nameFocus, equals: folder.id)
                    Toggle(
                        tr("folder.enabled"),
                        isOn: Binding(
                            get: { folder.enabled },
                            set: { value in
                                editor.changeFolder(folder.id) { $0.enabled = value }
                            }))
                    Text(
                        tr("disabled.folders.are.hidden.from.search")
                    ).font(.caption).foregroundStyle(.secondary)
                    if folder.name.count >= 235 {
                        Text(tr("name.of.255", folder.name.count))
                            .font(.caption)
                    }
                    LabeledContent(tr("shortcut")) {
                        ShortcutControl(session: session, id: folder.hotKeyID, label: folder.displayName)
                    }
                }
                if let issue = session.keyErrors[folder.hotKeyID] { Text(issue).foregroundStyle(.secondary) }
                Button(tr("delete.folder"), role: .destructive) {
                    editor.askRemoval(folder: folder)
                }
            }.formStyle(.grouped)
        } else {
            Text(tr("select.a.folder")).foregroundStyle(.secondary)
        }
    }

    private func verbatimToken(_ key: String) -> String {
        switch key {
        case "clipboard": return tr("clipboard")
        case "history:1": return tr("latest.history.item")
        case "history:1..3": return tr("last.three.items")
        case "cursor": return tr("cursor.position")
        case "date": return tr("today")
        case "time": return tr("current.time")
        case "datetime": return tr("date.and.time")
        case "weekday": return tr("weekday")
        case "date:dd.MM.yyyy": return tr("numeric.date")
        case "date+1d": return tr("tomorrow")
        case "date:endOfMonth": return tr("last.day.of.the.month")
        case "timestamp": return tr("unix.time")
        case "random:1..100": return tr("number.from.1.to.100")
        case "random:A,B,C": return tr("random.choice")
        case "uuid": return tr("uuid")
        default: return key
        }
    }
}
