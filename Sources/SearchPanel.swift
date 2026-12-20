import AppKit
import Combine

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
        title.lineBreakMode = .byClipping
        number.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        number.alignment = .right
        detail.font = .systemFont(ofSize: 11)
        detail.lineBreakMode = .byClipping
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
        title.stringValue = row.title
        detail.stringValue = row.secondary ?? ""
        number.stringValue = settings.numbers ? row.number.map(String.init) ?? "" : ""
        numberWidth.constant = settings.numbers && row.number != nil ? (row.number ?? 0 > 99 ? 30 : 19) : 0
        toolTip = row.tip
        setAccessibilityLabel(row.title)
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
        search.lineBreakMode = .byClipping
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
        footer.lineBreakMode = .byClipping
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
            if self.session.protectedSession { self.hide() } else if !self.menuOpen { self.refresh(keep: true) }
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
        case .folder(let id): search.placeholderString = session.folders.first(where: { $0.id == id })?.name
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
    func controlTextDidChange(_ obj: Notification) { refresh(keep: false) }
    @objc private func resetSearch() {
        searchFor("")
        panel.makeFirstResponder(search)
    }
    func searchFor(_ term: String) {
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
        let current = keep && results.indices.contains(selection) ? results[selection].pick : nil
        let index = selection
        results = session.rows(scope, matching: search.stringValue)
        clearButton.isHidden = search.stringValue.isEmpty
        let blank = results.isEmpty
        let height = min(maximumHeight, blank ? 190 : CGFloat(117 + min(results.count, 9) * 32))
        if abs(height - panel.frame.height) > 0.1 {
            var frame = panel.frame
            frame.origin.y = frame.maxY - height
            frame.size.height = height
            panel.setFrame(frame, display: visible, animate: false)
        }
        empty.stringValue =
            !search.stringValue.isEmpty
            ? localized("Ничего не найдено", "No results")
            : (scope == .history || scope == .main
                ? localized("Скопируйте текст, чтобы он появился в истории", "Copy something to start your history")
                : localized("Нет активных шаблонов", "No enabled snippets"))
        if search.stringValue.isEmpty && (scope == .history || scope == .main) {
            if session.denied {
                empty.stringValue = localized(
                    "Разрешите Clips читать буфер обмена в настройках macOS",
                    "Allow clipboard access for Clips in System Settings")
            } else if session.blocked {
                empty.stringValue = localized("Запись истории приостановлена", "Recording paused")
            }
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
    }
    private func updateFooter() {
        let isSelected = results.indices.contains(selection)
        let title =
            session.prefs.automatic && !session.needsAccessibility
            ? localized("Вставить", "Paste") : localized("Скопировать", "Copy")
        footerAction.title = title + "  ↩"
        footerAction.isEnabled = isSelected
        footerAction.isHidden = results.isEmpty
        if let message = session.message {
            footer.stringValue = message
            footer.toolTip = message
        } else if session.denied {
            footer.stringValue = localized("Нет доступа к буферу обмена", "Clipboard access denied")
            footer.toolTip = nil
        } else if session.blocked {
            footer.stringValue = localized("Запись приостановлена", "Recording paused")
            footer.toolTip = nil
        } else if isSelected, let clip = results[selection].clip {
            let stamp = DateFormatter()
            stamp.locale = Locale(identifier: Language.russian ? "ru_RU" : "en_US")
            stamp.dateFormat =
                Calendar.current.isDateInToday(clip.date)
                ? "HH:mm" : (Language.russian ? "d MMMM  HH:mm" : "MMMM d  HH:mm")
            footer.stringValue = clip.kind.name + "    " + stamp.string(from: clip.date)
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
    private func move(to index: Int) {
        guard !results.isEmpty else { return }
        let pos = (index % results.count + results.count) % results.count
        table.selectRowIndexes([pos], byExtendingSelection: false)
        table.scrollRowToVisible(pos)
    }
    private func activate(_ index: Int, keys: Set<KeyMod> = [], copy: Bool = false) {
        guard results.indices.contains(index) else { return }
        let pick = results[index].pick
        if case .history(let id) = pick, (try? session.prefs.action(keys)) == .remove {
            session.delete(id)
            return
        }
        hide()
        session.select(pick, keys: keys, pid: target, copyOnly: copy)
    }
    @objc private func clicked(_ sender: NSTableView) {
        activate(sender.clickedRow, keys: NSEvent.modifierFlags.subtracting(held).keyMods)
    }
    @objc private func choose() { activate(selection, keys: NSEvent.modifierFlags.subtracting(held).keyMods) }
    func route(_ event: NSEvent) -> Bool {
        if event.type == .flagsChanged {
            held.formIntersection(event.modifierFlags)
            return false
        }
        if let field = panel.fieldEditor(false, for: search) as? NSTextView, field.hasMarkedText() { return false }
        let mods = event.modifierFlags.subtracting(held).keyMods
        switch event.keyCode {
        case 53:
            if search.stringValue.isEmpty { hide() } else { searchFor("") }
        case 125: move(to: selection + 1)
        case 126: move(to: selection <= 0 ? results.count - 1 : selection - 1)
        case 116: move(to: max(0, selection - 9))
        case 121: move(to: min(results.count - 1, selection + 9))
        case 36, 76:
            if !event.isARepeat { activate(selection, keys: mods) }
        case 51, 117:
            // A held shortcut may have just cleared the search field. Never repeat into history.
            guard search.stringValue.isEmpty, mods == [.command], results.indices.contains(selection) else {
                return false
            }
            if !event.isARepeat, case .history(let id) = results[selection].pick { session.delete(id) }
        case 8 where mods == [.command]:
            if let editor = panel.fieldEditor(false, for: search) as? NSTextView, editor.selectedRange.length > 0 {
                return false
            }
            activate(selection, copy: true)
        case 43 where mods == [.command]:
            hide()
            session.command?("settings")
        default:
            if session.prefs.numericShortcuts, search.stringValue.isEmpty, mods.isEmpty,
                let digit = Int(event.charactersIgnoringModifiers ?? ""),
                let index = results.firstIndex(where: {
                    $0.number == (digit == 0 && !session.prefs.startZero ? 10 : digit)
                })
            {
                activate(index)
            } else {
                return false
            }
        }
        return true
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
        add("main", localized("Все записи", "All items"), "square.stack")
        add("history", localized("История", "History"), "clock")
        add("snippets", localized("Шаблоны", "Snippets"), "doc.text")
        menu.addItem(.separator())
        add("edit", localized("Изменить шаблоны", "Edit snippets"), "square.and.pencil")
        add(
            "pause",
            session.prefs.paused
                ? localized("Продолжить запись", "Resume recording")
                : localized("Приостановить запись", "Pause recording"),
            session.prefs.paused ? "play" : "pause")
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
        guard results.indices.contains(index) else { return nil }
        let menu = NSMenu()
        menu.delegate = self
        func add(_ id: String, _ title: String, _ icon: String) {
            let item = NSMenuItem(title: title, action: #selector(performAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.show(symbol(icon))
            menu.addItem(item)
        }
        if session.prefs.automatic && !session.needsAccessibility {
            add("choose", localized("Вставить", "Paste"), "doc.on.clipboard")
        }
        add("copy", localized("Скопировать", "Copy"), "doc.on.doc")
        if let clip = results[index].clip {
            if [.text, .rtf, .url].contains(clip.kind) {
                let canPaste = session.prefs.automatic && !session.needsAccessibility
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
            add("remove", localized("Удалить из истории", "Delete from history"), "trash")
        } else {
            add("edit", localized("Изменить шаблоны", "Edit snippets"), "square.and.pencil")
        }
        return menu
    }
    @objc private func performAction(_ item: NSMenuItem) {
        guard let action = item.representedObject as? String else { return }
        switch action {
        case "choose", "copy": activate(selection, copy: action == "copy")
        case "plain":
            guard results.indices.contains(selection), let id = results[selection].clip?.id else { return }
            hide()
            session.select(.history(id), pid: target, explicitAction: .plain)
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
