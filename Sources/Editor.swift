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
    var item: Snippet? {
        guard let folder, let selected = folder.snippets.first(where: { $0.id == itemID }),
            query.isEmpty
                || selected.matches(
                    SearchWords(query).outside(folder.displayName), index: session.snippetIndex[selected.id])
        else { return nil }
        return selected
    }
    var visibleSnippets: [Snippet] {
        guard let folder else { return [] }
        let q = SearchWords(query)
        if q.parts.isEmpty { return folder.snippets }
        let needs = q.outside(folder.displayName)
        if needs.isEmpty { return folder.snippets }
        return folder.snippets.filter { $0.matches(needs, index: session.snippetIndex[$0.id]) }
    }
    func select(_ id: UUID?) {
        guard id != folderID else { return }
        folderID = id
        query = ""
        itemID = folder?.snippets.first?.id
    }
    func appendFolder() {
        var next = session.folders
        let folder = Folder(name: localized("Новая папка", "New folder"))
        next.append(folder)
        session.updateFolders(next)
        select(folder.id)
        itemID = nil
        requestNameFocus.send(folder.id)
    }
    func appendSnippet() {
        if folder == nil { appendFolder() }
        guard let id = folderID else { return }
        let snippet = Snippet(name: localized("Новый шаблон", "New snippet"))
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
        changeFolder(f, delay: delay) { folder in
            guard let idx = folder.snippets.firstIndex(where: { $0.id == id }) else { return }
            change(&folder.snippets[idx])
            if editing, !query.isEmpty,
                !folder.snippets[idx].matches(SearchWords(query).outside(folder.displayName), index: nil)
            {
                // Keep typing in the same item. Never switch to a different match mid-keystroke.
                query = ""
                itemID = id
            }
        }
        if editing { updateDiagnostic() }
    }
    func duplicate(_ id: UUID) {
        guard let folder, let idx = folder.snippets.firstIndex(where: { $0.id == id }) else { return }
        var copy = folder.snippets[idx]
        copy.id = UUID()
        copy.name += localized(" копия", " copy")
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
    func removeFolder(_ id: UUID) {
        let next = session.folders.filter { $0.id != id }
        session.updateFolders(next)
        if folderID == id { select(next.first?.id) }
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
        alert.messageText = localized("Удаление «\(name.shortened(60))»", "Deleting “\(name.shortened(60))”")
        alert.informativeText =
            folder == nil
            ? localized("Отменить это действие нельзя", "This can’t be undone")
            : localized(
                "Все шаблоны этой папки также будут удалены", "All snippets in this folder will also be deleted")
        alert.addButton(withTitle: localized("Удалить", "Delete")).hasDestructiveAction = true
        alert.addButton(withTitle: localized("Отмена", "Cancel")).keyEquivalent = "\u{1B}"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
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
                    sample.clipboard = { localized("Пример", "Example") }
                    sample.history = { "Example \($0)" }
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
        sample.clipboard = { localized("Пример", "Example") }
        sample.history = { localized("Запись \($0)", "Entry \($0)") }
        do {
            let alert = NSAlert()
            alert.messageText = localized("Предпросмотр на примерах", "Preview with sample data")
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
        dialog.prompt = localized("Импортировать", "Import")
        dialog.message = localized(
            "Выберите один XML или все части одной выгрузки", "Choose a single XML file or all parts of an export")
        guard dialog.runModal() == .OK else { return }
        let urls = dialog.urls
        run(localized("Проверка XML", "Checking XML")) { [self] in
            var loaded = try await background { try SnippetXML.read(urls) }
            if loaded.contains(where: { $0.shortcut != nil || $0.snippets.contains(where: \.macros) }) {
                let question = NSAlert()
                question.messageText = localized(
                    "Подстановки и клавиши из файла", "Imported substitutions and shortcuts")
                question.informativeText = localized(
                    "Подстановки могут читать буфер и историю. Включайте их только для проверенных файлов",
                    "Substitutions may read the clipboard and history. Only enable them for trusted files.")
                question.addButton(withTitle: localized("Только текст", "Text only"))
                question.addButton(withTitle: localized("Включить", "Enable"))
                question.addButton(withTitle: localized("Отмена", "Cancel")).keyEquivalent = "\u{1B}"
                let answer = question.runModal()
                if answer == .alertFirstButtonReturn {
                    for i in loaded.indices {
                        loaded[i].shortcut = nil
                        for j in loaded[i].snippets.indices { loaded[i].snippets[j].macros = false }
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
            alert.messageText = localized("Импорт папок", "Import folders")
            alert.informativeText = localized(
                "Новые  \(plan.added)\nПовторы  \(plan.duplicates)\nОдноимённые с другим текстом  \(plan.conflicts)\nСуществующие папки сохранятся",
                "New  \(plan.added)\nDuplicates  \(plan.duplicates)\nSame name with changes  \(plan.conflicts)\nExisting folders will be kept."
            )
            alert.addButton(
                withTitle: plan.duplicates == 0
                    ? localized("Добавить", "Add") : localized("Пропустить повторы", "Skip duplicates"))
            if plan.duplicates > 0 { alert.addButton(withTitle: localized("Сохранить копии", "Keep copies")) }
            let cancel = alert.addButton(withTitle: localized("Отмена", "Cancel"))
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
                note.messageText = localized(
                    "Занятые сочетания будут пропущены", "Conflicting shortcuts will be skipped")
                note.informativeText =
                    merge.omitted.prefix(12).joined(separator: "\n") + (merge.omitted.count > 12 ? "\n…" : "")
                note.addButton(withTitle: localized("Продолжить", "Continue"))
                note.addButton(withTitle: localized("Отмена", "Cancel")).keyEquivalent = "\u{1B}"
                guard note.runModal() == .alertFirstButtonReturn else { return }
            }
            try Task.checkCancellation()
            guard session.folders == existing, session.prefs.shortcuts == keys else { throw Issue.changed }
            session.updateFolders(merge.folders)
            if let first = merge.folders.dropFirst(existing.count).first { select(first.id) }
        }
    }

    func exportXML() {
        let snapshot = session.folders
        run(localized("Подготовка XML", "Preparing XML")) { [self] in
            let parts = try await background { try SnippetXML.encodeParts(snapshot) }
            let destination: URL
            let notice = localized(
                "XML содержит все шаблоны в открытом виде, включая отключённые",
                "XML contains all snippets in plain text, including disabled ones.")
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
                dialog.prompt = localized("Сохранить", "Save")
                dialog.message =
                    localized(
                        "Будет создана папка с \(parts.count) файлами.\n",
                        "A folder with \(parts.count) files will be created.\n") + notice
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
            text.setAccessibilityLabel(localized("Текст шаблона", "Snippet text"))
            text.delegate = context.coordinator
            editor.textView = text
        }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView else { return }
        text.setAccessibilityLabel(localized("Текст шаблона", "Snippet text"))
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
        window.title = localized("Шаблоны", "Snippets")
        let host = NSHostingView(rootView: EditorView(session: session, editor: state))
        host.sizingOptions = []
        window.contentView = host
        window.center()
        if !session.demo { window.setFrameAutosaveName("ClipsEditorWindow") }
    }
    func show() {
        window.title = localized("Шаблоны", "Snippets")
        if !state.session.demo { NSApp.bringClipsForward() }
        window.makeKeyAndOrderFront(nil)
    }
}

private struct EditorView: View {
    @ObservedObject var session: Session
    @ObservedObject var editor: EditorState
    @FocusState private var nameFocus: UUID?
    var body: some View {
        VStack(spacing: 0) {
            if session.snippetError {
                HStack {
                    Label(
                        localized("Изменения не сохранены", "Unsaved changes"), systemImage: "exclamationmark.triangle")
                    Spacer()
                    Button(localized("Повторить", "Retry")) { session.saveFolders() }
                }.padding(9)
                Divider()
            }
            if session.folders.isEmpty {
                VStack(spacing: 16) {
                    Text(localized("Нет шаблонов", "No snippets")).font(.title2.weight(.semibold))
                    HStack(spacing: 10) {
                        Button(localized("Импортировать XML", "Import XML")) { editor.importXML() }
                        Button(localized("Новая папка", "New folder")) { editor.appendFolder() }
                            .keyboardShortcut("n", modifiers: [.command, .shift])
                        Button(localized("Создать шаблон", "New snippet")) { editor.appendSnippet() }
                            .keyboardShortcut("n", modifiers: .command)
                            .buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    folderList.frame(minWidth: 182, idealWidth: 196, maxWidth: 280)
                    snippetList.frame(minWidth: 190, idealWidth: 235, maxWidth: 330)
                    detail.frame(minWidth: 348, maxWidth: .infinity, maxHeight: .infinity)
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
                    Button(localized("Отменить", "Cancel")) { editor.cancel() }.keyboardShortcut(.cancelAction)
                }.padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .task(id: session.prefs.language) { editor.updateDiagnostic() }
        .alert(
            localized("Шаблоны", "Snippets"),
            isPresented: Binding(get: { editor.error != nil }, set: { if !$0 { editor.error = nil } })
        ) {
            Button("OK") { editor.error = nil }
        } message: {
            Text(editor.error ?? "")
        }
        .environment(\.locale, Locale(identifier: Language.russian ? "ru_RU" : "en_US"))
    }
    private var folderList: some View {
        VStack(spacing: 0) {
            List(selection: Binding(get: { editor.folderID }, set: { id in if let id { editor.select(id) } })) {
                Section(localized("Папки", "Folders")) {
                    ForEach(session.folders) { folder in
                        Label(
                            folder.enabled ? folder.displayName : folder.displayName + localized(" (выкл.)", " (off)"),
                            systemImage: "folder"
                        )
                        .lineLimit(1).opacity(folder.enabled ? 1 : 0.55)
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
                        var next = session.folders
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
                    Label(localized("Новая папка", "New folder"), systemImage: "folder.badge.plus")
                }
                .fixedSize()
                .keyboardShortcut("n", modifiers: [.command, .shift])
                Spacer(minLength: 0)
                Menu {
                    Button(localized("Импортировать XML", "Import XML")) { editor.importXML() }
                    Button(localized("Экспортировать XML", "Export XML")) { editor.exportXML() }.disabled(
                        session.folders.isEmpty)
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .menuStyle(.borderlessButton).fixedSize().help(localized("Импорт и экспорт", "Import and export"))
                .accessibilityLabel(localized("Импорт и экспорт", "Import and export"))
            }.buttonStyle(.borderless).padding(.horizontal, 12).frame(height: 38)
        }
    }

    @ViewBuilder private func folderCommands(_ folder: Folder) -> some View {
        Button(localized("Переименовать папку", "Rename folder")) {
            editor.select(folder.id)
            editor.query = ""
            editor.itemID = nil
            editor.requestNameFocus.send(folder.id)
        }
        Button(localized("Свойства папки", "Folder settings")) {
            editor.select(folder.id)
            editor.query = ""
            editor.itemID = nil
        }
        Button(folder.enabled ? localized("Отключить", "Disable") : localized("Включить", "Enable")) {
            editor.changeFolder(folder.id) { $0.enabled.toggle() }
        }
        Button(localized("Удалить папку", "Delete folder"), role: .destructive) { editor.askRemoval(folder: folder) }
    }
    private var snippetList: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(localized("Поиск", "Search"), text: $editor.query).textFieldStyle(.plain)
                if !editor.query.isEmpty {
                    Button {
                        editor.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }.buttonStyle(.plain).accessibilityLabel(localized("Очистить поиск", "Clear search"))
                }
                if let folder = editor.folder {
                    Button {
                        editor.query = ""
                        editor.itemID = nil
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .buttonStyle(.borderless).help(localized("Свойства папки", "Folder settings"))
                    .accessibilityLabel(localized("Свойства папки", "Folder settings"))
                    .contextMenu { folderCommands(folder) }
                }
            }.padding(.horizontal, 12).frame(height: 40)
            Divider()
            List(selection: $editor.itemID) {
                ForEach(editor.visibleSnippets) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.name.isEmpty ? localized("Без названия", "Untitled") : item.name)
                                .fontWeight(.medium).lineLimit(1)
                            if !item.enabled {
                                Text(localized("Выключен", "Off")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Text(
                            item.text.isEmpty
                                ? localized("Нет текста", "Empty")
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
                            ? localized("Нет шаблонов", "No snippets") : localized("Ничего не найдено", "No results")
                    )
                    .foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                Button {
                    editor.appendSnippet()
                } label: {
                    Label(localized("Новый шаблон", "New snippet"), systemImage: "plus")
                }
                .keyboardShortcut("n", modifiers: .command)
                Spacer()
                if let item = editor.item {
                    Button {
                        editor.askRemoval(item: item)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel(localized("Удалить шаблон", "Delete snippet"))
                }
            }.buttonStyle(.borderless).padding(.horizontal, 12).frame(height: 38)
        }
    }
    @ViewBuilder private func snippetCommands(_ item: Snippet) -> some View {
        Button(localized("Дублировать", "Duplicate")) { editor.duplicate(item.id) }
        Button(item.enabled ? localized("Отключить", "Disable") : localized("Включить", "Enable")) {
            editor.changeItem(item.id) { $0.enabled.toggle() }
        }
        if session.folders.count > 1 {
            Menu(localized("Переместить в", "Move to")) {
                ForEach(session.folders.filter { $0.id != editor.folderID }) { folder in
                    Button(folder.displayName) { editor.move(item.id, to: folder.id) }
                }
            }
        }
        Button(localized("Удалить", "Delete"), role: .destructive) { editor.askRemoval(item: item) }
    }

    @ViewBuilder private var detail: some View {
        if let item = editor.item {
            VStack(spacing: 0) {
                HStack {
                    TextField(
                        localized("Название шаблона", "Snippet name"),
                        text: Binding(
                            get: { item.name },
                            set: { value in
                                editor.changeItem(item.id, delay: true) { $0.name = String(value.prefix(255)) }
                            })
                    )
                    .font(.title3.weight(.semibold)).textFieldStyle(.plain)
                    .focused($nameFocus, equals: item.id)
                    Toggle(
                        localized("Шаблон активен", "Snippet enabled"),
                        isOn: Binding(
                            get: { item.enabled },
                            set: { value in
                                editor.changeItem(item.id) { $0.enabled = value }
                            })
                    ).toggleStyle(.switch).controlSize(.small).fixedSize()
                        .help(
                            localized(
                                "Отключённый шаблон скрыт из меню и поиска",
                                "Disabled snippets stay out of menus and search"))
                }.padding(.horizontal, 18).frame(height: 49)
                Divider()
                if item.name.count >= 235 {
                    Text(localized("Название   \(item.name.count) из 255", "Name   \(item.name.count) of 255")).font(
                        .caption
                    ).foregroundStyle(.secondary)
                }
                SnippetText(editor: editor, item: item)
                    .background(Color(nsColor: .textBackgroundColor))
                    .overlay(alignment: .topLeading) {
                        if item.text.isEmpty {
                            Text(localized("Текст шаблона", "Snippet text")).foregroundStyle(.tertiary)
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
                        localized(
                            "Осталось байт   \(mebibyte-item.text.utf8.count)",
                            "Bytes left   \(mebibyte-item.text.utf8.count)")
                    ).font(.caption).foregroundStyle(.secondary).padding(.vertical, 4)
                }
                Divider()
                HStack {
                    Toggle(
                        localized("Подстановки", "Substitutions"),
                        isOn: Binding(
                            get: { item.macros },
                            set: { value in
                                editor.changeItem(item.id) { $0.macros = value }
                            }))
                    Spacer()
                    if item.macros {
                        Button {
                            editor.previewTemplate()
                        } label: {
                            Image(systemName: "eye")
                        }
                        .accessibilityLabel(localized("Предпросмотр на примерах", "Preview with sample data"))
                        .help(localized("Предпросмотр без чтения буфера", "Preview without reading the clipboard"))
                        Menu {
                            ForEach(Template.examples, id: \.self) { token in
                                Button(verbatimToken(token)) { editor.insertToken(token) }
                            }
                            Divider()
                            Menu(localized("Преобразования", "Conversions")) {
                                ForEach(Template.filters, id: \.self) { filter in
                                    Button(filter) { editor.insertToken("clipboard|" + filter) }
                                }
                            }
                        } label: {
                            Label(localized("Вставить", "Insert"), systemImage: "curlybraces")
                        }
                        .fixedSize()
                    } else {
                        Text(localized("\(item.text.utf8.count) байт", "\(item.text.utf8.count) bytes"))
                            .foregroundStyle(.secondary).monospacedDigit()
                            .help(
                                localized(
                                    "Осталось байт   \(mebibyte-item.text.utf8.count)",
                                    "Bytes left   \(mebibyte-item.text.utf8.count)"))
                    }
                }.padding(.horizontal, 14).frame(height: 38)
            }
        } else if !editor.query.isEmpty {
            Text(localized("Выберите найденный шаблон", "Select a matching snippet")).foregroundStyle(.secondary)
        } else if let folder = editor.folder {
            Form {
                Section(localized("Свойства папки", "Folder settings")) {
                    TextField(
                        localized("Название", "Name"),
                        text: Binding(
                            get: { folder.name },
                            set: { value in
                                editor.changeFolder(folder.id, delay: true) { $0.name = String(value.prefix(255)) }
                            })
                    )
                    .focused($nameFocus, equals: folder.id)
                    Toggle(
                        localized("Папка активна", "Folder enabled"),
                        isOn: Binding(
                            get: { folder.enabled },
                            set: { value in
                                editor.changeFolder(folder.id) { $0.enabled = value }
                            }))
                    Text(
                        localized(
                            "Отключённая папка скрыта из поиска и меню. Её сочетание свободно",
                            "Disabled folders are hidden from search and menus. Their shortcut is released.")
                    ).font(.caption).foregroundStyle(.secondary)
                    if folder.name.count >= 235 {
                        Text(localized("Название   \(folder.name.count) из 255", "Name   \(folder.name.count) of 255"))
                            .font(.caption)
                    }
                    LabeledContent(localized("Клавиши", "Shortcut")) {
                        ShortcutControl(session: session, id: folder.hotKeyID, label: folder.displayName)
                    }
                }
                if let issue = session.keyErrors[folder.hotKeyID] { Text(issue).foregroundStyle(.secondary) }
                Button(localized("Удалить папку", "Delete folder"), role: .destructive) {
                    editor.askRemoval(folder: folder)
                }
            }.formStyle(.grouped)
        } else {
            Text(localized("Выберите папку", "Select a folder")).foregroundStyle(.secondary)
        }
    }

    private func verbatimToken(_ key: String) -> String {
        switch key {
        case "clipboard": return localized("Буфер обмена", "Clipboard")
        case "history:1": return localized("Последняя запись", "Latest history item")
        case "history:1..3": return localized("Три последние записи", "Last three items")
        case "cursor": return localized("Положение курсора", "Cursor position")
        case "date": return localized("Сегодня", "Today")
        case "time": return localized("Текущее время", "Current time")
        case "datetime": return localized("Дата и время", "Date and time")
        case "weekday": return localized("День недели", "Weekday")
        case "date:dd.MM.yyyy": return localized("Дата цифрами", "Numeric date")
        case "date+1d": return localized("Завтра", "Tomorrow")
        case "date:endOfMonth": return localized("Последний день месяца", "Last day of the month")
        case "timestamp": return localized("Время Unix", "Unix time")
        case "random:1..100": return localized("Число от 1 до 100", "Number from 1 to 100")
        case "random:A,B,C": return localized("Случайный вариант", "Random choice")
        case "uuid": return localized("Идентификатор UUID", "UUID")
        default: return key
        }
    }
}
