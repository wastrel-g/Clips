import AppKit
import Combine

/// Short feedback when the menu bar icon is hidden. It must not move keyboard focus away from the destination.
@MainActor
final class ActionNotice {
    private let window = NSPanel(
        contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    private let text = NSTextField(wrappingLabelWithString: "")
    private var last: String?
    private var hideTask: Task<Void, Never>?

    init() {
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .floating
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.transient, .moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        let surface = NSVisualEffectView()
        surface.state = .active
        surface.material = .popover
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 12
        surface.layer?.masksToBounds = true
        text.font = .systemFont(ofSize: 13)
        text.maximumNumberOfLines = 4
        text.lineBreakMode = .byWordWrapping
        surface.addSubview(text)
        window.contentView = surface
    }

    func update(_ notice: String?) {
        guard last != notice else { return }
        last = notice
        hideTask?.cancel()
        window.orderOut(nil)
        guard let notice, let screen = NSScreen.main else { return }
        let area = screen.visibleFrame.insetBy(dx: 18, dy: 18)
        let width = min(345, area.width)
        text.stringValue = notice
        text.preferredMaxLayoutWidth = width - 28
        let height = ceil(text.intrinsicContentSize.height) + 22
        text.frame = NSRect(x: 14, y: 11, width: width - 28, height: height - 22)
        window.setFrame(
            NSRect(x: area.maxX - width, y: area.maxY - height, width: width, height: height), display: false)
        window.orderFrontRegardless()
        NSAccessibility.post(
            element: window, notification: .announcementRequested,
            userInfo: [.announcement: notice, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled { self?.window.orderOut(nil) }
        }
    }
}

private final class PickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var route: ((NSEvent) -> Bool)?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown || event.type == .flagsChanged, route?(event) == true { return }
        super.sendEvent(event)
    }
}

private final class ResultsTable: NSTableView {
    var context: ((Int) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
        let i = row(at: convert(event.locationInWindow, from: nil))
        guard i >= 0 else { return nil }
        selectRowIndexes([i], byExtendingSelection: false)
        return context?(i)
    }
}

private final class ResultRow: NSTableRowView {
    // The search field keeps focus while the table has a keyboard selection.
    override var isEmphasized: Bool {
        get { true }
        set {}
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        isSelected ? .emphasized : .normal
    }
    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let fill = NSColor.selectedContentBackgroundColor.usingColorSpace(.sRGB) ?? NSColor.controlAccentColor
        fill.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 9, dy: 0.5), xRadius: 7, yRadius: 7).fill()
    }
}
private final class ResultCell: NSTableCellView {
    let title = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    let number = NSTextField(labelWithString: "")
    let art = NSImageView()
    private var artWidth: NSLayoutConstraint!
    private var numberWidth: NSLayoutConstraint!

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = .systemFont(ofSize: 13)
        title.lineBreakMode = .byTruncatingTail
        number.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        number.alignment = .right
        detail.font = .systemFont(ofSize: 11)
        detail.lineBreakMode = .byTruncatingTail
        art.imageScaling = .scaleProportionallyDown
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for v in [number, art, title, detail] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            v.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        artWidth = art.widthAnchor.constraint(equalToConstant: 24)
        numberWidth = number.widthAnchor.constraint(equalToConstant: 22)
        NSLayoutConstraint.activate([
            number.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4), numberWidth,
            art.leadingAnchor.constraint(equalTo: number.trailingAnchor, constant: 5),
            artWidth, art.heightAnchor.constraint(equalToConstant: 24),
            title.leadingAnchor.constraint(equalTo: art.trailingAnchor, constant: 7),
            title.trailingAnchor.constraint(equalTo: detail.leadingAnchor, constant: -8),
            detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            detail.widthAnchor.constraint(lessThanOrEqualToConstant: 124),
        ])
        textField = title
        imageView = art
        recolor()
    }
    required init?(coder: NSCoder) { nil }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { recolor() } }
    private func recolor() {
        let picked = backgroundStyle == .emphasized
        title.textColor = picked ? .alternateSelectedControlTextColor : .labelColor
        detail.textColor = picked ? .alternateSelectedControlTextColor : .secondaryLabelColor
        number.textColor = detail.textColor
        art.contentTintColor = detail.textColor
    }
    func configure(_ row: Row, _ settings: Preferences) {
        let display = row.image(settings, popup: true)
        art.image = display
        artWidth.constant = display == nil && !settings.icons ? 0 : 26
        let displayTitle = row.excerpt ?? row.title
        let rich = NSMutableAttributedString(string: displayTitle, attributes: [.font: NSFont.systemFont(ofSize: 13)])
        for word in row.words.parts {
            if let range = displayTitle.range(
                of: word.text, options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive])
            {
                rich.addAttribute(
                    .font, value: NSFont.boldSystemFont(ofSize: 13), range: NSRange(range, in: displayTitle))
            }
        }
        title.attributedStringValue = rich
        detail.stringValue = row.secondary ?? ""
        number.stringValue = settings.numbers ? row.number.map(String.init) ?? "" : ""
        numberWidth.constant = settings.numbers && row.number != nil ? (row.number ?? 0 > 99 ? 30 : 19) : 0
        toolTip = row.tip
        let type = row.clip?.typeLabel ?? localized("Шаблон", "Snippet")
        setAccessibilityLabel([type, displayTitle, row.secondary].compactMap { $0 }.joined(separator: ", "))
    }
}

@MainActor
final class SearchPanel: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSWindowDelegate,
    NSMenuDelegate
{
    private let session: Session
    private let panel = PickerPanel(
        contentRect: .init(x: 0, y: 0, width: 458, height: 414),
        styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: false)
    private let table = ResultsTable()
    private let search = NSTextField()
    private let glass = NSImageView()
    private let clearButton = NSButton()
    private let scroll = NSScrollView()
    private let empty = NSTextField(wrappingLabelWithString: "")
    private let more = NSButton()
    private let footer = NSTextField(labelWithString: "")
    private let footerAction = NSButton()
    private var scope = Scope.main
    private var results = [Row]()
    private var target: pid_t?
    private var userMoved = false
    private var activeMods = Set<KeyMod>()
    private var listVersion = -1
    private var queryTask: Task<[Row], Never>?
    private var searchRevision = 0
    private var deferredKeys: Set<KeyMod>?
    private var emptyAction: String?
    private var awaitingCapture = false
    private var loading: Bool {
        queryTask != nil || awaitingCapture || session.capturePending > 0 || listVersion != session.listVersion
    }
    var actionTitle: String { footerAction.title }
    var selectedItem: Pick? { results.indices.contains(selection) ? results[selection].pick : nil }

    private var canPaste: Bool {
        session.prefs.automatic && (session.demo ? !session.needsAccessibility : PasteTarget.canPaste(to: target))
    }
    private var held: NSEvent.ModifierFlags = []
    private var observation: AnyCancellable?
    private var menuOpen = false
    private var clickMonitor: Any?
    private var hiding = false
    private var maximumHeight: CGFloat = 405
    var window: NSWindow { panel }
    var visible: Bool { panel.isVisible }
    var count: Int { results.count }
    var selection: Int { table.selectedRow }

    init(_ session: Session) {
        self.session = session
        super.init()
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .popUpMenu
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        panel.delegate = self
        let box = NSVisualEffectView()
        box.material = .popover
        box.state = .active
        box.blendingMode = .behindWindow
        box.wantsLayer = true
        box.layer?.cornerRadius = 18
        box.layer?.cornerCurve = .continuous
        box.layer?.masksToBounds = true
        box.layer?.borderWidth = 0.6
        box.layer?.borderColor = NSColor.separatorColor.cgColor
        panel.contentView = box
        search.delegate = self
        search.focusRingType = .none
        search.isBordered = false
        search.drawsBackground = false
        search.font = .systemFont(ofSize: 17)
        search.isBezeled = false
        search.usesSingleLineMode = true
        search.lineBreakMode = .byTruncatingTail
        (search.cell as? NSTextFieldCell)?.isScrollable = true
        glass.image = symbol("magnifyingglass", size: 16)
        glass.contentTintColor = .secondaryLabelColor
        clearButton.image = symbol("xmark.circle.fill", label: localized("Очистить поиск", "Clear search"), size: 13)
        clearButton.isBordered = false
        clearButton.contentTintColor = .tertiaryLabelColor
        clearButton.target = self
        clearButton.action = #selector(resetSearch)
        clearButton.setAccessibilityLabel(localized("Очистить поиск", "Clear search"))
        search.setAccessibilityLabel(localized("Поиск", "Search"))
        more.image = symbol("gearshape", label: localized("Действия", "Actions"), size: 16)
        more.isBordered = false
        more.bezelStyle = .accessoryBarAction
        more.target = self
        more.action = #selector(menu)
        more.setAccessibilityLabel(localized("Действия", "Actions"))
        more.contentTintColor = .secondaryLabelColor
        empty.alignment = .center
        empty.textColor = .secondaryLabelColor
        empty.font = .systemFont(ofSize: 13)
        footer.font = .systemFont(ofSize: 11)
        footer.textColor = .secondaryLabelColor
        footer.lineBreakMode = .byWordWrapping
        footer.maximumNumberOfLines = 2
        footer.preferredMaxLayoutWidth = 272
        footer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footerAction.isBordered = false
        footerAction.font = .systemFont(ofSize: 11, weight: .medium)
        footerAction.contentTintColor = .secondaryLabelColor
        footerAction.target = self
        footerAction.action = #selector(choose)
        let topRule = NSBox()
        let bottomRule = NSBox()
        topRule.boxType = .separator
        bottomRule.boxType = .separator
        for v in [glass, search, clearButton, more, scroll, empty, footer, footerAction, topRule, bottomRule]
            as [NSView]
        {
            v.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(v)
        }
        let column = NSTableColumn(identifier: .init("value"))
        column.resizingMask = .autoresizingMask
        column.minWidth = 160
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 32
        table.intercellSpacing = NSSize(width: 0, height: 1)
        table.delegate = self
        table.dataSource = self
        table.allowsEmptySelection = true
        table.backgroundColor = .clear
        table.focusRingType = .none
        table.usesAlternatingRowBackgroundColors = false
        table.target = self
        table.action = #selector(clicked(_:))
        table.context = { [weak self] row in self?.contextual(row) }
        table.setAccessibilityLabel(localized("Результаты", "Results"))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 15),
            glass.widthAnchor.constraint(equalToConstant: 20),
            glass.centerYAnchor.constraint(equalTo: box.topAnchor, constant: 25),
            search.leadingAnchor.constraint(equalTo: glass.trailingAnchor, constant: 8),
            search.topAnchor.constraint(equalTo: box.topAnchor, constant: 14),
            search.heightAnchor.constraint(equalToConstant: 26),
            search.trailingAnchor.constraint(equalTo: clearButton.leadingAnchor, constant: -4),
            clearButton.centerYAnchor.constraint(equalTo: glass.centerYAnchor),
            clearButton.trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -3),
            clearButton.widthAnchor.constraint(equalToConstant: 21),
            clearButton.heightAnchor.constraint(equalToConstant: 21),
            more.centerYAnchor.constraint(equalTo: search.centerYAnchor, constant: -1),
            more.widthAnchor.constraint(equalToConstant: 28),
            more.heightAnchor.constraint(equalToConstant: 28),
            more.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -11),
            topRule.topAnchor.constraint(equalTo: box.topAnchor, constant: 50),
            topRule.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            topRule.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topRule.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 1),
            scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -1),
            scroll.bottomAnchor.constraint(equalTo: bottomRule.topAnchor, constant: -6),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            empty.widthAnchor.constraint(lessThanOrEqualTo: box.widthAnchor, constant: -52),
            bottomRule.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            bottomRule.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            bottomRule.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -36),
            footer.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 17),
            footer.centerYAnchor.constraint(equalTo: box.bottomAnchor, constant: -19),
            footer.trailingAnchor.constraint(lessThanOrEqualTo: footerAction.leadingAnchor, constant: -8),
            footerAction.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -15),
            footerAction.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            footerAction.heightAnchor.constraint(equalToConstant: 25),
        ])
        observation = session.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
            guard let self, self.visible else { return }
            if self.session.protectedSession {
                self.hide()
            } else if !self.menuOpen {
                if self.session.listVersion != self.listVersion
                    || self.awaitingCapture != (self.session.capturePending > 0)
                {
                    self.refresh(keep: true)
                } else {
                    self.updateFooter()
                }
            }
        }
        panel.initialFirstResponder = search
        panel.setAccessibilityTitle("Clips")
        connect()
    }
    func open(_ scope: Scope, shortcut: KeyChord? = nil, at point: NSPoint? = nil) {
        if visible && self.scope == scope {
            hide()
            return
        }
        self.scope = scope
        target = session.demo ? nil : session.target
        userMoved = false
        activeMods = []
        deferredKeys = nil
        held = NSEvent.modifierFlags.intersection(shortcut?.modifiers ?? [])
        search.stringValue = ""
        search.setAccessibilityLabel(localized("Поиск", "Search"))
        more.setAccessibilityLabel(localized("Действия", "Actions"))
        clearButton.setAccessibilityLabel(localized("Очистить поиск", "Clear search"))
        table.setAccessibilityLabel(localized("Результаты", "Results"))
        switch scope {
        case .main: search.placeholderString = localized("История и шаблоны", "History and snippets")
        case .history: search.placeholderString = localized("Поиск в истории", "Search history")
        case .snippets: search.placeholderString = localized("Поиск в шаблонах", "Search snippets")
        case .folder(let id): search.placeholderString = session.folders.first(where: { $0.id == id })?.displayName
        }
        let anchor = point ?? NSEvent.mouseLocation
        let safe =
            (NSScreen.screens.first(where: { $0.frame.contains(anchor) }) ?? NSScreen.main)?.visibleFrame.insetBy(
                dx: 8, dy: 8) ?? NSRect(x: 0, y: 0, width: 960, height: 680)
        let width = min(458, safe.width)
        let height = min(405, safe.height)
        maximumHeight = height
        let x = min(safe.maxX - width, max(safe.minX, anchor.x - 44))
        let y = max(safe.minY, min(safe.maxY - height, anchor.y - height + 28))
        panel.setFrame(.init(x: x, y: y, width: width, height: height), display: false)
        refresh(keep: false)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(search)
        table.sizeLastColumnToFit()
        if clickMonitor == nil && !session.demo {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
                [weak self] _ in
                guard let self, !self.menuOpen else { return }
                self.hide()
            }
        }
    }

    func hide() {
        guard !hiding else { return }
        hiding = true
        queryTask?.cancel()
        queryTask = nil
        awaitingCapture = false
        deferredKeys = nil
        searchRevision += 1
        defer { hiding = false }
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
        if panel.isVisible { panel.orderOut(nil) }
        results.removeAll()
        search.stringValue = ""
        table.reloadData()
    }
    func windowDidResignKey(_ notification: Notification) {
        if !menuOpen && !session.demo && visible { hide() }
    }
    func controlTextDidChange(_ obj: Notification) {
        userMoved = false
        deferredKeys = nil
        refresh(keep: false)
    }
    @objc private func resetSearch() {
        searchFor("")
        panel.makeFirstResponder(search)
    }
    func searchFor(_ term: String) {
        userMoved = false
        deferredKeys = nil
        search.stringValue = term
        if let editor = search.currentEditor() {
            editor.selectedRange = NSRange(location: term.utf16.count, length: 0)
        }
        refresh(keep: false)
    }
    func numberOfRows(in tableView: NSTableView) -> Int { results.count }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("selection")
        let view = tableView.makeView(withIdentifier: id, owner: nil) as? ResultRow ?? ResultRow()
        view.identifier = id
        return view
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard results.indices.contains(row) else { return nil }
        let id = NSUserInterfaceItemIdentifier("item")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? ResultCell ?? ResultCell(frame: .zero)
        cell.identifier = id
        cell.configure(results[row], session.prefs)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateFooter() }
    private func refresh(keep: Bool) {
        let term = search.stringValue
        listVersion = session.listVersion
        clearButton.isHidden = term.isEmpty
        search.setAccessibilityLabel(localized("Поиск", "Search"))
        more.setAccessibilityLabel(localized("Действия", "Actions"))
        clearButton.setAccessibilityLabel(localized("Очистить поиск", "Clear search"))
        table.setAccessibilityLabel(localized("Результаты", "Results"))
        searchRevision += 1
        let revision = searchRevision
        queryTask?.cancel()
        queryTask = nil
        awaitingCapture = session.capturePending > 0
        if awaitingCapture {
            updateFooter()
            return
        }
        let snapshot = session.snapshot
        let currentScope = scope
        if (snapshot.history.count > 100 || snapshot.snippetIndex.count > 30 || snapshot.folders.count > 60
            || snapshot.folders.contains(where: { $0.snippets.count > 100 })) && !term.isEmpty
        {
            let job = Task.detached(priority: .userInitiated) { snapshot.rows(currentScope, matching: term) }
            queryTask = job
            updateFooter()
            Task { [weak self] in
                let rows = await job.value
                guard let self, revision == self.searchRevision, !job.isCancelled,
                    self.listVersion == self.session.listVersion
                else { return }
                self.queryTask = nil
                self.present(rows, keep: keep)
            }
        } else {
            present(snapshot.rows(scope, matching: term), keep: keep)
        }
    }

    private func present(_ rows: [Row], keep: Bool) {
        let current = keep && userMoved ? selectedItem : nil
        let index = selection
        results = rows
        let blank = results.isEmpty
        let height = min(maximumHeight, blank ? 190 : CGFloat(117 + min(results.count, 9) * 32))
        if abs(height - panel.frame.height) > 0.1 {
            var frame = panel.frame
            frame.origin.y = frame.maxY - height
            frame.size.height = height
            panel.setFrame(frame, display: visible, animate: false)
        }
        emptyAction = nil
        if !search.stringValue.isEmpty {
            empty.stringValue = localized("Ничего не найдено", "No results")
            emptyAction = "resetSearch"
        } else if scope != .main && scope != .history {
            let any = session.folders.contains { !$0.snippets.isEmpty }
            empty.stringValue =
                any
                ? localized("Нет активных шаблонов", "No enabled snippets")
                : localized("Шаблонов пока нет", "No snippets yet")
            emptyAction = "edit"
        } else if session.readOnly {
            empty.stringValue = Issue.recovery.localizedDescription
            emptyAction = "general"
        } else if session.denied {
            empty.stringValue = localized(
                "Для записи истории разрешите доступ к буферу", "Allow clipboard access to record history")
            emptyAction = "general"
        } else if session.recordingPaused {
            empty.stringValue = localized("Запись истории приостановлена", "Recording paused")
            emptyAction = "pause"
        } else if session.prefs.enabled.isEmpty {
            empty.stringValue = localized("Все форматы отключены", "All formats are off")
            emptyAction = "formats"
        } else if !session.prefs.enabled.contains(.text) {
            empty.stringValue = localized(
                "История пуста. Запись текста выключена", "History is empty. Text recording is off")
            emptyAction = "formats"
        } else {
            empty.stringValue = localized(
                "Скопируйте текст, чтобы он появился в истории", "Copy something to start your history")
        }
        empty.isHidden = !blank
        scroll.isHidden = blank
        table.reloadData()
        if let current, !blank {
            move(to: results.firstIndex(where: { $0.pick == current }) ?? min(index, results.count - 1))
        } else if !blank && (session.prefs.firstSelected || !search.stringValue.isEmpty) {
            move(to: 0)
        } else {
            table.deselectAll(nil)
        }
        updateFooter()
        if let keys = deferredKeys {
            deferredKeys = nil
            if !session.pendingPaste && session.writeProblem == nil && visible { activate(selection, keys: keys) }
        }
    }
    private func updateFooter() {
        let isSelected = results.indices.contains(selection)
        footerAction.isEnabled = isSelected
        footerAction.isHidden = false
        footerAction.contentTintColor = .secondaryLabelColor
        if loading || session.pendingPaste {
            footer.stringValue =
                session.pendingPaste
                ? localized("Завершаю предыдущий выбор", "Finishing previous selection")
                : localized("Обновление списка", "Updating results")
            footerAction.isEnabled = false
            footerAction.isHidden = true
            return
        }
        if isSelected {
            do {
                let verb = try session.resolve(results[selection].pick, keys: activeMods)
                let label: String
                switch verb {
                case .remove: label = localized("Удалить", "Delete")
                case .pasteRemove:
                    label =
                        canPaste
                        ? localized("Вставить и удалить", "Paste and delete") : localized("Скопировать", "Copy")
                case .plain:
                    label =
                        canPaste
                        ? localized("Вставить текст", "Paste text") : localized("Скопировать текст", "Copy text")
                case nil: label = canPaste ? localized("Вставить", "Paste") : localized("Скопировать", "Copy")
                }
                if verb == .remove || (verb == .pasteRemove && canPaste) { footerAction.contentTintColor = .systemRed }
                footerAction.title = label + "  ↩"
            } catch {
                footerAction.isEnabled = false
                footerAction.isHidden = true
                footer.stringValue = error.localizedDescription
                footer.toolTip = footer.stringValue
                return
            }
        } else {
            footerAction.isHidden = !results.isEmpty || emptyAction == nil
            footerAction.isEnabled = !footerAction.isHidden
            switch emptyAction {
            case "resetSearch": footerAction.title = localized("Очистить поиск", "Clear search")
            case "formats": footerAction.title = localized("Форматы", "Formats")
            case "pause": footerAction.title = localized("Продолжить запись", "Resume")
            case "edit": footerAction.title = localized("Редактор шаблонов", "Edit snippets")
            default: footerAction.title = localized("Настройки", "Settings")
            }
        }
        if let message = session.statusText {
            footer.stringValue = message
            footer.toolTip = message
        } else if session.canUndoDeletion {
            footer.stringValue = localized("Отменить удаление  ⌘Z", "Undo deletion  ⌘Z")
            footer.toolTip = nil
        } else if session.denied {
            footer.stringValue = localized("Нет доступа к буферу обмена", "Clipboard access denied")
            footer.toolTip = nil
        } else if session.blocked {
            footer.stringValue = localized("Запись приостановлена", "Recording paused")
            footer.toolTip = nil
        } else if isSelected, let clip = results[selection].clip {
            let stamp = DateFormatter()
            stamp.locale = Locale(identifier: Language.russian ? "ru_RU" : "en_US")
            let copied = clip.copiedAt ?? clip.date
            stamp.dateFormat =
                Calendar.current.isDateInToday(copied)
                ? "HH:mm" : (Language.russian ? "d MMMM  HH:mm" : "MMMM d  HH:mm")
            footer.stringValue =
                clip.typeLabel + localized("    Скопировано ", "    Copied ") + stamp.string(from: copied)
            footer.toolTip = nil
        } else if results.isEmpty {
            footer.stringValue =
                search.stringValue.isEmpty
                ? localized("Esc  Закрыть", "Esc  Close") : localized("Esc  Сбросить поиск", "Esc  Clear search")
            footer.toolTip = nil
        } else {
            footer.stringValue = isSelected ? localized("Шаблон", "Snippet") : localized("↑ ↓  Выбрать", "↑ ↓  Select")
            footer.toolTip = nil
        }
    }
    private func move(to index: Int, manual: Bool = false) {
        if manual {
            userMoved = true
            deferredKeys = nil
        }
        guard !results.isEmpty else { return }
        let pos = (index % results.count + results.count) % results.count
        table.selectRowIndexes([pos], byExtendingSelection: false)
        table.scrollRowToVisible(pos)
    }
    private func activate(_ index: Int, keys: Set<KeyMod> = [], copy: Bool = false) {
        guard results.indices.contains(index) else { return }
        guard !loading else { return }
        let pick = results[index].pick
        do {
            let verb = try session.resolve(pick, keys: keys, copyOnly: copy)
            if case .history(let id) = pick, verb == .remove {
                session.delete(id)
                return
            }
        } catch {
            session.report(error)
            updateFooter()
            return
        }
        hide()
        session.select(pick, keys: keys, pid: target, copyOnly: copy)
    }
    @objc private func clicked(_ sender: NSTableView) {
        activate(sender.clickedRow, keys: NSEvent.modifierFlags.subtracting(held).keyMods)
    }
    @objc private func choose() {
        if results.isEmpty, let emptyAction {
            if emptyAction == "resetSearch" {
                resetSearch()
            } else {
                hide()
                session.command?(emptyAction)
            }
        } else {
            activate(selection, keys: NSEvent.modifierFlags.subtracting(held).keyMods)
        }
    }
    func route(_ event: NSEvent) -> Bool {
        if !menuOpen && ((session.capturePending > 0 && !awaitingCapture) || session.listVersion != listVersion) {
            refresh(keep: true)
        }
        if event.type == .flagsChanged {
            held.formIntersection(event.modifierFlags)
            activeMods = event.modifierFlags.subtracting(held).keyMods
            updateFooter()
            return false
        }
        if menuOpen { return false }
        if let button = panel.firstResponder as? NSButton, event.keyCode != 53 {
            if [36, 76].contains(event.keyCode) {
                if !event.isARepeat { button.performClick(nil) }
                return true
            }
            return false
        }
        if let field = panel.fieldEditor(false, for: search) as? NSTextView, field.hasMarkedText() { return false }
        let mods = event.modifierFlags.subtracting(held).keyMods
        activeMods = mods
        if loading && [36, 76].contains(event.keyCode) {
            if !event.isARepeat && deferredKeys == nil { deferredKeys = mods }
            return true
        }
        if loading && event.keyCode != 53 { return false }
        switch event.keyCode {
        case 53:
            if search.stringValue.isEmpty { hide() } else { searchFor("") }
        case 125: move(to: selection + 1, manual: true)
        case 126: move(to: selection <= 0 ? results.count - 1 : selection - 1, manual: true)
        case 116: move(to: max(0, selection - 9), manual: true)
        case 121: move(to: min(results.count - 1, selection + 9), manual: true)
        case 36, 76:
            if !event.isARepeat { activate(selection, keys: mods) }
        case 51, 117:
            // A held shortcut may have just cleared the search field. Never repeat into history.
            guard search.stringValue.isEmpty, mods == [.command], results.indices.contains(selection) else {
                return false
            }
            if !event.isARepeat, case .history(let id) = results[selection].pick { session.delete(id) }
        case 6 where mods == [.command] && search.stringValue.isEmpty && session.canUndoDeletion:
            if !event.isARepeat { session.undoDeletion() }
        case 49 where mods.isEmpty && (search.stringValue.isEmpty || panel.firstResponder === table):
            if !event.isARepeat { previewSelection() }
        case 8 where mods == [.command]:
            if let editor = panel.fieldEditor(false, for: search) as? NSTextView, editor.selectedRange.length > 0 {
                return false
            }
            activate(selection, copy: true)
        case 43 where mods == [.command]:
            hide()
            session.command?("settings")
        default:
            if session.prefs.numericShortcuts, session.prefs.numbers, search.stringValue.isEmpty, mods.isEmpty,
                let digit = Int(event.charactersIgnoringModifiers ?? ""),
                let index = results.firstIndex(where: {
                    $0.number == (digit == 0 && !session.prefs.startZero ? 10 : digit)
                }), table.visibleRect.contains(table.rect(ofRow: index))
            {
                if !event.isARepeat { activate(index) }
            } else {
                return false
            }
        }
        return true
    }
    private func previewSelection() {
        guard results.indices.contains(selection), results[selection].clip?.hidden != true else { return }
        let selected = results[selection]
        let preview = NSAlert()
        preview.messageText = selected.clip?.typeLabel ?? selected.title
        let full = [selected.content, selected.clip?.address, selected.clip?.indexedText, selected.clip?.recognized]
            .compactMap { $0 }.joined(separator: "\n")
        preview.informativeText = full.isEmpty ? selected.title : full.clipped(1600)
        if let clip = selected.clip, let count = clip.imageItems?.count, let scanned = clip.scannedImages,
            scanned < count
        {
            preview.informativeText =
                localized(
                    "Для распознавания выбрано изображений   \(scanned) из \(count)",
                    "Images selected for recognition   \(scanned) of \(count)") + "\n\n" + preview.informativeText
        }
        preview.addButton(withTitle: localized("Закрыть", "Close")).keyEquivalent = "\u{1B}"
        menuOpen = true
        defer { menuOpen = false }
        preview.runModal()
    }
    @objc private func menu() {
        let menu = NSMenu()
        func add(_ id: String, _ title: String, _ icon: String) {
            let item = NSMenuItem(title: title, action: #selector(performAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.show(symbol(icon))
            menu.addItem(item)
        }
        if let text = session.statusText { add("details", text, "info.circle") }
        if session.writeProblem != nil {
            add("retryCapture", localized("Повторить запись", "Retry saving"), "arrow.clockwise")
        }
        if session.canUndoDeletion {
            add("undoDeletion", localized("Отменить удаление", "Undo deletion"), "arrow.uturn.backward")
        }
        if session.pendingRemoval != nil {
            add("confirmRemoval", localized("Удалить вставленную запись", "Delete pasted item"), "trash")
        }
        add("main", localized("Все записи", "All items"), "square.stack")
        add("history", localized("История", "History"), "clock")
        add("snippets", localized("Шаблоны", "Snippets"), "doc.text")
        menu.addItem(.separator())
        add("edit", localized("Изменить шаблоны", "Edit snippets"), "square.and.pencil")
        add(
            "pause",
            session.recordingPaused
                ? localized("Продолжить запись", "Resume recording")
                : localized("Приостановить запись", "Pause recording"),
            session.recordingPaused ? "play" : "pause")
        if session.prefs.clearMenu { add("clear", localized("Очистить историю", "Clear history"), "trash") }
        add("settings", localized("Настройки", "Settings"), "gearshape")
        menu.delegate = self
        menu.popUp(positioning: nil, at: .init(x: 0, y: more.bounds.height), in: more)
    }
    func menuWillOpen(_ menu: NSMenu) { menuOpen = true }
    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
        DispatchQueue.main.async { [weak self] in
            guard let self, self.visible else { return }
            self.refresh(keep: true)
            self.panel.makeFirstResponder(self.search)
        }
    }
    private func contextual(_ index: Int) -> NSMenu? {
        guard !loading, results.indices.contains(index) else { return nil }
        let menu = NSMenu()
        menu.delegate = self
        func add(_ id: String, _ title: String, _ icon: String) {
            let item = NSMenuItem(title: title, action: #selector(performAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.show(symbol(icon))
            menu.addItem(item)
        }
        let canPaste = self.canPaste
        if canPaste {
            add("choose", localized("Вставить", "Paste"), "doc.on.clipboard")
        }
        add("copy", localized("Скопировать", "Copy"), "doc.on.doc")
        if let clip = results[index].clip {
            if !clip.hidden { add("preview", localized("Просмотреть", "Preview"), "eye") }
            if clip.address != nil { add("address", localized("Скопировать адрес", "Copy address"), "link") }
            if clip.kind == .files && !clip.hidden {
                add("paths", localized("Скопировать путь", "Copy path"), "doc.on.doc")
            }
            if clip.address != nil && clip.supportsPlain {
                add("label", localized("Скопировать текст", "Copy text"), "textformat")
            } else if clip.supportsPlain {
                add(
                    "plain",
                    canPaste
                        ? localized("Вставить без форматирования", "Paste as Plain Text")
                        : localized("Скопировать без форматирования", "Copy as Plain Text"), "textformat")
            }
            if let text = clip.recognized, !text.isEmpty {
                add("ocr", localized("Взять текст с изображения", "Use text from image"), "text.viewfinder")
            }
            menu.addItem(.separator())
            if let images = clip.imageItems, !images.isEmpty, session.prefs.ocr, session.prefs.enabled.contains(.image),
                !session.blocked
            {
                let title = localized("Скопировать текст с изображения", "Copy text from image")
                let group = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                let sub = NSMenu(title: title)
                for index in images {
                    let child = NSMenuItem(
                        title: localized("Изображение \(index+1)", "Image \(index+1)"),
                        action: #selector(copyImage(_:)), keyEquivalent: "")
                    child.target = self
                    child.tag = index
                    child.representedObject = clip.id
                    sub.addItem(child)
                }
                group.submenu = sub
                menu.addItem(group)
            }
            if !session.readOnly { add("remove", localized("Удалить из истории", "Delete from history"), "trash") }
        } else {
            add("edit", localized("Изменить шаблоны", "Edit snippets"), "square.and.pencil")
        }
        return menu
    }
    @objc private func copyImage(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID else { return }
        hide()
        session.copyImageText(id, index: item.tag)
    }

    @objc private func performAction(_ item: NSMenuItem) {
        guard let action = item.representedObject as? String else { return }
        switch action {
        case "details":
            let alert = NSAlert()
            alert.messageText = "Clips"
            alert.informativeText = session.statusText ?? ""
            alert.runModal()
        case "preview": previewSelection()
        case "address", "paths":
            guard results.indices.contains(selection), let id = results[selection].clip?.id else { return }
            hide()
            session.select(action == "address" ? .address(id) : .paths(id), pid: target, copyOnly: true)
        case "choose", "copy": activate(selection, copy: action == "copy")
        case "plain", "label":
            guard results.indices.contains(selection), let id = results[selection].clip?.id else { return }
            hide()
            session.select(.history(id), pid: target, copyOnly: action == "label", explicitAction: .plain)
        case "ocr", "remove":
            guard results.indices.contains(selection), let id = results[selection].clip?.id else { return }
            if action == "ocr" {
                hide()
                session.select(.recognized(id), pid: target)
            } else {
                session.delete(id)
            }
        case "main", "history", "snippets":
            scope = action == "history" ? .history : (action == "snippets" ? .snippets : .main)
            search.placeholderString = item.title
            searchFor("")
        default:
            hide()
            session.command?(action)
        }
    }

    func connect() { panel.route = { [weak self] in self?.route($0) ?? false } }
}
