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

final class PickerPanel: NSPanel {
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
    private let pin = NSImageView()
    private var pinWidth: NSLayoutConstraint!
    private var marking = false
    private var marked = false
    private var artWidth: NSLayoutConstraint!
    private var numberWidth: NSLayoutConstraint!

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = .systemFont(ofSize: 13)
        title.lineBreakMode = .byTruncatingTail
        number.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        number.alignment = .right
        pin.image = symbol("pin.fill", size: 11)
        detail.font = .systemFont(ofSize: 11)
        detail.lineBreakMode = .byTruncatingTail
        art.imageScaling = .scaleProportionallyDown
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for v in [number, art, title, detail, pin] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
            v.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
        }
        artWidth = art.widthAnchor.constraint(equalToConstant: 24)
        numberWidth = number.widthAnchor.constraint(equalToConstant: 22)
        pinWidth = pin.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            number.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4), numberWidth,
            art.leadingAnchor.constraint(equalTo: number.trailingAnchor, constant: 5),
            artWidth, art.heightAnchor.constraint(equalToConstant: 24),
            title.leadingAnchor.constraint(equalTo: art.trailingAnchor, constant: 7),
            title.trailingAnchor.constraint(equalTo: detail.leadingAnchor, constant: -8),
            detail.trailingAnchor.constraint(equalTo: pin.leadingAnchor),
            pin.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9), pinWidth,
            pin.heightAnchor.constraint(equalToConstant: 15),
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
        pin.contentTintColor = detail.textColor
        if marking && marked { number.textColor = picked ? .controlAccentColor : .alternateSelectedControlTextColor }
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard marking else { return }
        let picked = backgroundStyle == .emphasized
        let width: CGFloat = number.stringValue.count > 2 ? 30 : 18
        let rect = NSRect(x: number.frame.midX - width / 2, y: bounds.midY - 9, width: width, height: 18)
        let badge = NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9)
        if marked {
            (picked ? NSColor.alternateSelectedControlTextColor : NSColor.controlAccentColor).setFill()
            badge.fill()
        } else {
            (picked ? NSColor.alternateSelectedControlTextColor : NSColor.secondaryLabelColor).setStroke()
            badge.lineWidth = 1.2
            badge.stroke()
        }
    }
    func configure(_ row: Row, _ settings: Preferences, selecting: Bool, rank: Int?) {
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
        let pinned = row.clip?.isPinned == true
        pinWidth.constant = pinned ? 20 : 0
        pin.isHidden = !pinned
        marking = selecting
        marked = rank != nil
        let value = selecting ? rank : (settings.numbers ? row.number : nil)
        number.alignment = selecting ? .center : .right
        number.stringValue = value.map(String.init) ?? ""
        numberWidth.constant = selecting || value != nil ? ((value ?? 0) > 99 ? 30 : 19) : 0
        recolor()
        toolTip = row.tip
        let type = row.clip?.typeLabel ?? tr("snippet")
        var labels = [type, displayTitle, row.secondary].compactMap { $0 }
        if pinned { labels.append(tr("accessibility.pinned")) }
        if let rank {
            labels.append(tr("selected.number", rank))
        } else if selecting {
            labels.append(tr("not.selected"))
        }
        setAccessibilityLabel(labels.joined(separator: ", "))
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
    private let multiple = NSButton()
    private var multipleWidth: NSLayoutConstraint!
    private var footerHeight: NSLayoutConstraint!
    private let batchBar = NSStackView()
    private let joinSeparator = NSPopUpButton(frame: .zero, pullsDown: false)
    private let reverse = NSButton()
    private let preview = NSButton()
    private let sequential = NSButton()
    private let next = NSButton()
    private let back = NSButton()
    private let again = NSButton()
    private let skip = NSButton()
    private let cancel = NSButton()
    private let previewScroll = NSScrollView()
    private let previewText = NSTextView()
    private(set) var selecting = false
    private(set) var marked = [UUID]() {
        didSet { ranks = Dictionary(uniqueKeysWithValues: marked.enumerated().map { ($0.element, $0.offset + 1) }) }
    }
    private var ranks = [UUID: Int]()
    var previewing: Bool { !previewScroll.isHidden }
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
    private var queryTask: Task<SearchResult, Never>?
    private var filter = HistoryFilter()
    private let conditions = NSButton()
    private var headerHeight: NSLayoutConstraint!
    private var panelLanguage: Language?
    private var suggestion: String?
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
        clearButton.image = symbol("xmark.circle.fill", label: tr("clear.search"), size: 13)
        clearButton.isBordered = false
        clearButton.contentTintColor = .tertiaryLabelColor
        clearButton.target = self
        clearButton.action = #selector(resetSearch)
        clearButton.setAccessibilityLabel(tr("clear.search"))
        multiple.image = symbol("checklist", size: 16)
        multiple.isBordered = false
        multiple.bezelStyle = .accessoryBarAction
        multiple.target = self
        multiple.action = #selector(toggleSelectionMode)
        multipleWidth = multiple.widthAnchor.constraint(equalToConstant: 28)
        search.setAccessibilityLabel(tr("search"))
        more.image = symbol("gearshape", label: tr("actions"), size: 16)
        more.isBordered = false
        more.bezelStyle = .accessoryBarAction
        more.target = self
        more.action = #selector(menu)
        more.setAccessibilityLabel(tr("actions"))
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
        configureBatchBar()
        conditions.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        conditions.isBordered = false
        conditions.font = .systemFont(ofSize: 11, weight: .medium)
        conditions.contentTintColor = .controlAccentColor
        conditions.lineBreakMode = .byTruncatingMiddle
        conditions.target = self
        conditions.action = #selector(showFilters)
        headerHeight = topRule.topAnchor.constraint(equalTo: box.topAnchor, constant: 50)
        for v in [
            glass, search, clearButton, multiple, more, scroll, empty, previewScroll, batchBar, footer, footerAction,
            topRule, bottomRule, conditions,
        ]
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
        table.setAccessibilityLabel(tr("results"))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        footerHeight = bottomRule.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -36)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 15),
            glass.widthAnchor.constraint(equalToConstant: 20),
            glass.centerYAnchor.constraint(equalTo: box.topAnchor, constant: 25),
            search.leadingAnchor.constraint(equalTo: glass.trailingAnchor, constant: 8),
            search.topAnchor.constraint(equalTo: box.topAnchor, constant: 14),
            search.heightAnchor.constraint(equalToConstant: 26),
            search.trailingAnchor.constraint(equalTo: clearButton.leadingAnchor, constant: -4),
            clearButton.centerYAnchor.constraint(equalTo: glass.centerYAnchor),
            clearButton.trailingAnchor.constraint(equalTo: multiple.leadingAnchor, constant: -3),
            clearButton.widthAnchor.constraint(equalToConstant: 21),
            clearButton.heightAnchor.constraint(equalToConstant: 21),
            multiple.trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -3),
            multiple.centerYAnchor.constraint(equalTo: more.centerYAnchor), multipleWidth,
            multiple.heightAnchor.constraint(equalToConstant: 28),
            more.centerYAnchor.constraint(equalTo: search.centerYAnchor, constant: -1),
            more.widthAnchor.constraint(equalToConstant: 28),
            more.heightAnchor.constraint(equalToConstant: 28),
            more.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -11),
            headerHeight,
            conditions.topAnchor.constraint(equalTo: box.topAnchor, constant: 46),
            conditions.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 16),
            conditions.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -16),
            conditions.heightAnchor.constraint(equalToConstant: 24),
            topRule.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            topRule.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topRule.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 1),
            scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -1),
            scroll.bottomAnchor.constraint(equalTo: bottomRule.topAnchor, constant: -6),
            previewScroll.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 10),
            previewScroll.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -10),
            previewScroll.topAnchor.constraint(equalTo: scroll.topAnchor),
            previewScroll.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            empty.widthAnchor.constraint(lessThanOrEqualTo: box.widthAnchor, constant: -52),
            bottomRule.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            bottomRule.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            footerHeight,
            batchBar.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 15),
            batchBar.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -15),
            batchBar.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -36),
            batchBar.heightAnchor.constraint(equalToConstant: 31),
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
    func open(_ scope: Scope, shortcut: KeyChord? = nil, at point: NSPoint? = nil, selecting: Bool = false) {
        if visible && self.scope == scope {
            hide()
            return
        }
        filter = HistoryFilter()
        self.scope = scope
        self.selecting = selecting && session.pasteQueue == nil && (scope == .main || scope == .history)
        marked = []
        closePreview()
        target = session.demo ? nil : session.target
        userMoved = false
        activeMods = []
        deferredKeys = nil
        held = NSEvent.modifierFlags.intersection(shortcut?.modifiers ?? [])
        search.stringValue = ""
        search.setAccessibilityLabel(tr("search"))
        more.setAccessibilityLabel(tr("actions"))
        clearButton.setAccessibilityLabel(tr("clear.search"))
        table.setAccessibilityLabel(tr("results"))
        joinSeparator.removeAllItems()
        joinSeparator.addItems(withTitles: JoinSeparator.allCases.map(\.title))
        updatePlaceholder()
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
        selecting = false
        marked = []
        closePreview()
        filter = HistoryFilter()
        suggestion = nil
        conditions.title = ""
        conditions.toolTip = nil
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
        let rank = results[row].clip.flatMap { ranks[$0.captureID] }
        cell.configure(results[row], session.prefs, selecting: selecting, rank: rank)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateFooter() }
    private func refresh(keep: Bool) {
        closePreview()
        if panelLanguage != Language.current {
            panelLanguage = Language.current
            let currentSeparator = separator
            joinSeparator.removeAllItems()
            joinSeparator.addItems(withTitles: JoinSeparator.allCases.map(\.title))
            joinSeparator.selectItem(at: currentSeparator.rawValue)
            updatePlaceholder()
        }
        let term = search.stringValue
        listVersion = session.listVersion
        clearButton.isHidden = term.isEmpty
        search.setAccessibilityLabel(tr("search"))
        more.setAccessibilityLabel(tr("actions"))
        clearButton.setAccessibilityLabel(tr("clear.search"))
        table.setAccessibilityLabel(tr("results"))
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
        let currentScope = selecting ? .history : scope
        let filter = self.filter
        let batch = selecting
        let composing = (search.currentEditor() as? NSTextView)?.hasMarkedText() == true
        @Sendable func find() -> SearchResult {
            snapshot.search(currentScope, query: term, filter: filter, composing: composing, selecting: batch)
        }
        let largeSnippets =
            currentScope != .history
            && (snapshot.snippetIndex.count > 30
                || snapshot.folders.count > 60 || snapshot.folders.contains(where: { $0.snippets.count > 100 })
                || snapshot.folders.reduce(0) { $0 + ($1.enabled ? $1.snippets.count : 0) } > 200)
        if (snapshot.history.count > 100 || largeSnippets) && !term.isEmpty {
            let job = Task.detached(priority: .userInitiated) { find() }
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
            present(find(), keep: keep)
        }
    }

    private func present(_ response: SearchResult, keep: Bool) {
        let rows = response.rows
        suggestion = response.suggestion
        let summary = [filter.active ? filter.title : nil, suggestion.map { value in tr("other.layout", value) }]
            .compactMap { $0 }.joined(separator: "  ·  ")
        conditions.isHidden = summary.isEmpty
        conditions.title = summary
        conditions.toolTip = summary
        conditions.isEnabled = scope == .main || scope == .history
        headerHeight.constant = summary.isEmpty ? 50 : 74
        let current = keep && userMoved ? selectedItem : nil
        let index = selection
        if selecting {
            let eligible = Set(session.history.filter { $0.canGroup(session.prefs) }.map(\.captureID))
            if !marked.allSatisfy(eligible.contains) {
                marked.removeAll { !eligible.contains($0) }
                session.notify(tr("selection.changed.review.the.items"))
            }
            results = rows.filter { $0.clip.map { eligible.contains($0.captureID) } == true }
        } else {
            results = rows
        }
        let blank = results.isEmpty
        let controls = selecting || session.pasteQueue != nil
        let height = min(
            maximumHeight,
            max(
                controls ? 246 : 0,
                (blank ? 190 : CGFloat(117 + min(results.count, 9) * 32)) + (controls ? 36 : 0)
                    + (summary.isEmpty ? 0 : 24)))
        if abs(height - panel.frame.height) > 0.1 {
            var frame = panel.frame
            frame.origin.y = frame.maxY - height
            frame.size.height = height
            panel.setFrame(frame, display: visible, animate: false)
        }
        emptyAction = nil
        if filter.active {
            empty.stringValue = tr("no.items.match.these.filters")
            emptyAction = "resetFilters"
        } else if !search.stringValue.isEmpty {
            empty.stringValue = tr("no.results")
            emptyAction = "resetSearch"
        } else if selecting && !session.history.isEmpty {
            empty.stringValue = tr("no.items.available.for.selection")
        } else if scope != .main && scope != .history {
            let any = session.folders.contains { !$0.snippets.isEmpty }
            empty.stringValue =
                any
                ? tr("no.enabled.snippets")
                : tr("no.snippets.yet")
            emptyAction = "edit"
        } else if session.readOnly {
            empty.stringValue = Issue.recovery.localizedDescription
            emptyAction = "general"
        } else if session.denied {
            empty.stringValue = tr("allow.clipboard.access.to.record.history")
            emptyAction = "general"
        } else if session.recordingPaused {
            empty.stringValue = tr("history.paused")
            emptyAction = "pause"
        } else if session.prefs.enabled.isEmpty {
            empty.stringValue = tr("all.formats.are.off")
            emptyAction = "formats"
        } else if !session.prefs.enabled.contains(.text) {
            empty.stringValue = tr("history.is.empty.text.recording.is")
            emptyAction = "formats"
        } else {
            empty.stringValue = tr("copy.something.to.start.your.history")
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
            if !selecting && !session.pendingPaste && session.writeProblem == nil && visible {
                activate(selection, keys: keys)
            }
        }
    }
    private func updateFooter() {
        updateBatchBar()
        let isSelected = results.indices.contains(selection)
        footerAction.isEnabled = isSelected
        footerAction.isHidden = false
        footerAction.contentTintColor = .secondaryLabelColor
        if loading || session.pendingPaste {
            footer.stringValue =
                session.pendingPaste
                ? tr("finishing.previous.selection")
                : tr("updating.results")
            footerAction.isEnabled = false
            footerAction.isHidden = true
            return
        }
        if selecting {
            let count = marked.count
            let plain = canJoin
            footerAction.title =
                canPaste
                ? tr("paste.together")
                : tr("selection.copy")
            footerAction.isEnabled = plain && !session.denied
            footerAction.isHidden = count == 0
            let tip: String
            if count == 0 {
                tip = tr("click.items.or.press.space.to")
            } else if !plain {
                tip = tr("selected.use.the.queue.for.mixed", count)
            } else if previewing {
                tip = tr("preview.esc.to.go.back")
            } else {
                tip = tr("selected.reorder", count)
            }
            footer.stringValue = session.statusText ?? tip
            footer.toolTip = footer.stringValue
            return
        }
        if isSelected {
            do {
                let verb = try session.resolve(results[selection].pick, keys: activeMods)
                let label: String
                switch verb {
                case .remove: label = tr("delete")
                case .pasteRemove:
                    label =
                        canPaste
                        ? tr("paste.and.delete") : tr("copy")
                case .plain:
                    label =
                        canPaste
                        ? tr("paste.text") : tr("copy.text")
                case nil: label = canPaste ? tr("paste") : tr("copy")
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
            case "resetFilters": footerAction.title = tr("reset.all")
            case "resetSearch": footerAction.title = tr("clear.search")
            case "formats": footerAction.title = tr("formats")
            case "pause": footerAction.title = tr("resume")
            case "edit": footerAction.title = tr("snippet.editor")
            default: footerAction.title = tr("settings")
            }
        }
        if let message = session.statusText {
            footer.stringValue = message
            footer.toolTip = message
        } else if session.canUndoDeletion {
            footer.stringValue = tr("undo.deletion.z")
            footer.toolTip = nil
        } else if session.denied {
            footer.stringValue = tr("clipboard.access.denied")
            footer.toolTip = nil
        } else if session.blocked {
            footer.stringValue = tr("recording.paused")
            footer.toolTip = nil
        } else if isSelected, let clip = results[selection].clip {
            let stamp = DateFormatter()
            stamp.locale = Language.locale
            let copied = clip.copiedAt ?? clip.date
            stamp.setLocalizedDateFormatFromTemplate(Calendar.current.isDateInToday(copied) ? "jm" : "MMMMdjm")
            footer.stringValue =
                clip.typeLabel + tr("copied") + stamp.string(from: copied)
            footer.toolTip = nil
        } else if results.isEmpty {
            footer.stringValue =
                search.stringValue.isEmpty
                ? tr("esc.close") : tr("esc.clear.search")
            footer.toolTip = nil
        } else {
            footer.stringValue = isSelected ? tr("snippet") : tr("select")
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
        if selecting {
            toggleMark(at: index)
            return
        }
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
        if selecting {
            merge(copyOnly: false)
        } else if results.isEmpty, let emptyAction {
            if emptyAction == "resetFilters" {
                setFilter(HistoryFilter())
            } else if emptyAction == "resetSearch" {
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
            if !selecting && !event.isARepeat && deferredKeys == nil { deferredKeys = mods }
            return true
        }
        if loading && event.keyCode != 53 { return false }
        if selecting && event.keyCode != 53 {
            switch event.keyCode {
            case 36, 76:
                if !event.isARepeat {
                    if mods == [.option] { enqueue() } else if mods.isEmpty { merge(copyOnly: false) }
                }
                return true
            case 49
            where mods == [.shift] || (mods.isEmpty && (search.stringValue.isEmpty || panel.firstResponder === table)):
                if !event.isARepeat {
                    if previewing { togglePreview() } else { toggleMark(at: selection) }
                }
                return true
            case 125 where mods == [.command], 126 where mods == [.command]:
                moveMark(event.keyCode == 125 ? 1 : -1)
                return true
            case 8 where mods == [.command]:
                if let editor = panel.firstResponder as? NSTextView, editor.selectedRange.length > 0 { return false }
                if !event.isARepeat { merge(copyOnly: true) }
                return true
            case 15 where mods == [.command]:
                if !event.isARepeat { reverseOrder() }
                return true
            case 34 where mods == [.command]:
                if !event.isARepeat { togglePreview() }
                return true
            case 51, 117:
                return search.stringValue.isEmpty && mods == [.command]
            default:
                if previewing && event.keyCode != 37 { return false }
            }
        }
        switch event.keyCode {
        case 53:
            if previewing {
                togglePreview()
            } else if !search.stringValue.isEmpty {
                searchFor("")
            } else if selecting {
                toggleSelectionMode()
            } else {
                hide()
            }
        case 3 where mods == [.command] && (scope == .main || scope == .history): if !event.isARepeat { showFilters() }
        case 37 where mods == [.command]:
            if !event.isARepeat { toggleSelectionMode() }
        case 35 where mods == [.command]:
            if !event.isARepeat { togglePin() }
        case 45 where mods == [.command] && session.pasteQueue != nil:
            if !event.isARepeat, session.pasteQueue?.changed(target) == false, session.pasteQueue?.collecting == false {
                advance()
            }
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
            if !selecting, session.prefs.numericShortcuts, session.prefs.numbers, search.stringValue.isEmpty,
                mods.isEmpty,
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
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        preview.informativeText = full.isEmpty ? selected.title : full.clipped(1600)
        if let clip = selected.clip, let count = clip.imageItems?.count, let scanned = clip.scannedImages,
            scanned < count
        {
            preview.informativeText =
                tr("images.selected.for.recognition.of", scanned, count) + "\n\n" + preview.informativeText
        }
        preview.addButton(withTitle: tr("close")).keyEquivalent = "\u{1B}"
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
            add("retryCapture", tr("retry.saving"), "arrow.clockwise")
        }
        if session.canUndoDeletion {
            add("undoDeletion", tr("undo.deletion"), "arrow.uturn.backward")
        }
        if session.pendingRemoval != nil {
            add("confirmRemoval", tr("delete.pasted.item"), "trash")
        }
        if scope == .main || scope == .history {
            let filters = NSMenuItem(title: tr("history.filters") + "  ⌘F", action: nil, keyEquivalent: "")
            filters.submenu = filterMenu()
            menu.addItem(filters)
            if session.pasteQueue == nil && !session.blocked {
                add("collect", tr("collect.into.queue"), "record.circle")
            }
        }
        add("main", tr("all.items"), "square.stack")
        add("history", tr("history"), "clock")
        add("snippets", tr("snippets"), "doc.text")
        menu.addItem(.separator())
        add("edit", tr("edit.snippets"), "square.and.pencil")
        add(
            "pause",
            session.recordingPaused
                ? tr("resume.recording")
                : tr("pause.recording"),
            session.recordingPaused ? "play" : "pause")
        if session.prefs.clearMenu { add("clear", tr("action.clear.history"), "trash") }
        add("settings", tr("settings"), "gearshape")
        menu.delegate = self
        menu.popUp(positioning: nil, at: .init(x: 0, y: more.bounds.height), in: more)
    }
    func menuWillOpen(_ menu: NSMenu) { menuOpen = true }
    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
        DispatchQueue.main.async { [weak self] in
            guard let self, self.visible else { return }
            if !self.menuOpen {
                self.refresh(keep: true)
                self.panel.makeFirstResponder(self.search)
            }
        }
    }
    func contextual(_ index: Int) -> NSMenu? {
        guard !loading, results.indices.contains(index) else { return nil }
        let menu = NSMenu()
        menu.delegate = self
        func add(_ id: String, _ title: String, _ icon: String) {
            let item = NSMenuItem(title: title, action: #selector(performAction(_:)), keyEquivalent: "")
            if id == "pin" { item.keyEquivalent = "p" }
            item.target = self
            item.representedObject = id
            item.show(symbol(icon))
            menu.addItem(item)
        }
        if let clip = results[index].clip, !clip.hidden {
            if !session.readOnly, clip.isPinned || clip.canGroup(session.prefs) {
                add(
                    "pin", clip.isPinned ? tr("unpin") : tr("pin"),
                    clip.isPinned ? "pin.slash" : "pin")
            }
            if clip.canGroup(session.prefs), session.pasteQueue == nil {
                if selecting {
                    let marked = ranks[clip.captureID] != nil
                    add(
                        "mark", marked ? tr("deselect") : tr("selection.mark"),
                        marked ? "minus.circle" : "checkmark.circle")
                    if marked {
                        add("earlier", tr("move.earlier"), "arrow.up")
                        add("later", tr("move.later"), "arrow.down")
                    }
                    return menu
                }
                add("mark", tr("select.multiple"), "checklist")
            }
            if !menu.items.isEmpty { menu.addItem(.separator()) }
        }
        let canPaste = self.canPaste
        if canPaste {
            add("choose", tr("paste"), "doc.on.clipboard")
        }
        add("copy", tr("copy"), "doc.on.doc")
        if let clip = results[index].clip {
            if !session.blocked, clip.canGroup(session.prefs) {
                if clip.supportsPlain { add("editCopy", CopyAction.edit.title, "pencil") }
                if session.prefs.enabled.contains(.image) {
                    let images =
                        clip.imageItems
                        ?? (clip.kind == .image || clip.formats?.contains(.image) == true
                            || (clip.kind == .files && Media.isImageName(clip.title)) ? [0] : [])
                    if !images.isEmpty {
                        let title = CopyAction.qr(0).title
                        let parent = images.count > 1 ? NSMenu(title: title) : menu
                        for index in images {
                            let name = images.count > 1 ? tr("image.number", index + 1) : title
                            let child = parent.addItem(
                                withTitle: name, action: #selector(readCode(_:)), keyEquivalent: "")
                            child.target = self
                            child.tag = index
                            child.representedObject = clip.captureID
                        }
                        if parent !== menu {
                            menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = parent
                        }
                    }
                }
            }
            if !clip.hidden { add("preview", tr("preview"), "eye") }
            if clip.address != nil { add("address", tr("copy.address"), "link") }
            if clip.kind == .files && !clip.hidden {
                add("paths", tr("copy.path"), "doc.on.doc")
            }
            if clip.address != nil && clip.supportsPlain {
                add("label", tr("copy.text"), "textformat")
            } else if clip.supportsPlain {
                add(
                    "plain",
                    canPaste
                        ? tr("action.paste.plain")
                        : tr("copy.as.plain.text"), "textformat")
            }
            if let text = clip.recognized, !text.isEmpty {
                add("ocr", tr("use.text.from.image"), "text.viewfinder")
            }
            menu.addItem(.separator())
            if let images = clip.imageItems, !images.isEmpty, session.prefs.ocr, session.prefs.enabled.contains(.image),
                !session.blocked
            {
                let title = tr("copy.text.from.image")
                let group = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                let sub = NSMenu(title: title)
                for index in images {
                    let child = NSMenuItem(
                        title: tr("image.number", index + 1),
                        action: #selector(copyImage(_:)), keyEquivalent: "")
                    child.target = self
                    child.tag = index
                    child.representedObject = clip.id
                    sub.addItem(child)
                }
                group.submenu = sub
                menu.addItem(group)
            }
            if !session.readOnly { add("remove", tr("delete.from.history"), "trash") }
        } else {
            add("edit", tr("edit.snippets"), "square.and.pencil")
        }
        return menu
    }
    @objc private func readCode(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID, let clip = session.history.first(where: { $0.captureID == id })
        else { return }
        hide()
        session.openCopy(clip, action: .qr(item.tag), pid: target)
    }
    @objc private func copyImage(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID else { return }
        hide()
        session.copyImageText(id, index: item.tag)
    }

    @objc private func performAction(_ item: NSMenuItem) {
        guard let action = item.representedObject as? String else { return }
        switch action {
        case "editCopy":
            guard results.indices.contains(selection), let clip = results[selection].clip else { return }
            hide()
            session.openCopy(clip, action: .edit, pid: target)
        case "pin": togglePin()
        case "mark":
            if !selecting {
                guard results.indices.contains(selection), let clip = results[selection].clip, !loading else { return }
                toggleSelectionMode()
                if selecting { marked = [clip.captureID] }
                redrawMarks()
            } else {
                toggleMark(at: selection)
            }
        case "earlier": moveMark(-1)
        case "later": moveMark(1)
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
            selecting = false
            marked = []
            filter = HistoryFilter()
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

extension SearchPanel {
    private var canJoin: Bool {
        !marked.isEmpty && !session.history.contains { ranks[$0.captureID] != nil && !$0.supportsPlain }
    }

    private var separator: JoinSeparator { JoinSeparator(rawValue: joinSeparator.indexOfSelectedItem) ?? .line }

    private func configureBatchBar() {
        batchBar.orientation = .horizontal
        batchBar.alignment = .centerY
        batchBar.spacing = 8
        batchBar.isHidden = true
        joinSeparator.controlSize = .small
        joinSeparator.target = self
        joinSeparator.action = #selector(changeSeparator)
        for (button, action) in [
            (reverse, #selector(reverseOrder)), (preview, #selector(togglePreview)), (sequential, #selector(enqueue)),
            (back, #selector(queueAction(_:))), (again, #selector(queueAction(_:))), (skip, #selector(queueAction(_:))),
            (next, #selector(advance)), (cancel, #selector(cancelSequence)),
        ] {
            button.controlSize = .small
            button.bezelStyle = .rounded
            button.font = .systemFont(ofSize: 12, weight: .medium)
            button.target = self
            button.action = action
        }
        for button in [reverse, preview, back, again, skip] {
            button.bezelStyle = .accessoryBarAction
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.widthAnchor.constraint(equalToConstant: 25).isActive = true
            button.heightAnchor.constraint(equalToConstant: 25).isActive = true
        }
        reverse.image = symbol("arrow.up.arrow.down", size: 14)
        preview.image = symbol("eye", size: 15)
        batchBar.setViews([joinSeparator, reverse, preview, cancel, back, again, skip], in: .leading)
        batchBar.setViews([sequential, next], in: .trailing)
        for view in batchBar.views { view.isHidden = true }
        previewScroll.isHidden = true
        previewScroll.drawsBackground = false
        previewScroll.hasVerticalScroller = true
        previewScroll.autohidesScrollers = true
        previewText.isEditable = false
        previewText.isRichText = false
        previewText.isHorizontallyResizable = false
        previewText.isVerticallyResizable = true
        previewText.drawsBackground = false
        previewText.textContainerInset = NSSize(width: 4, height: 6)
        previewText.textContainer?.widthTracksTextView = true
        previewText.autoresizingMask = [.width]
        previewText.font = .systemFont(ofSize: 13)
        previewScroll.documentView = previewText
    }

    private func updateBatchBar() {
        let queue = session.pasteQueue
        let allowed = (scope == .main || scope == .history) && queue == nil
        multiple.isHidden = !allowed
        multipleWidth.constant = allowed ? 28 : 0
        multiple.contentTintColor = selecting ? .controlAccentColor : .secondaryLabelColor
        let label =
            selecting
            ? tr("end.selection") : tr("selection.start")
        multiple.toolTip = label + "  ⌘L"
        multiple.setAccessibilityLabel(label)
        let busy = session.pendingPaste || loading
        let expanded = selecting || queue != nil
        batchBar.isHidden = !expanded
        footerHeight.constant = expanded ? -72 : -36
        guard expanded else {
            // Hidden stack views can still impose the combined intrinsic width
            // of selection controls and queue controls on the panel.
            for view in batchBar.views { view.isHidden = true }
            return
        }
        for (button, title, icon) in [
            (back, tr("back"), "backward.end"), (again, tr("repeat"), "repeat"), (skip, tr("skip"), "forward"),
        ] {
            button.isHidden = selecting || queue?.collecting == true || queue?.changed(target) == true
            button.isEnabled =
                !busy && queue?.changed(target) == false && (button !== back || (queue?.position ?? 0) > 0)
            button.image = symbol(icon, size: 14)
            button.toolTip = title
            button.setAccessibilityLabel(title)
        }
        for control in [joinSeparator, reverse, preview, sequential] as [NSControl] { control.isHidden = !selecting }
        cancel.isHidden = selecting
        next.isHidden = selecting
        if selecting {
            let join = canJoin
            reverse.isEnabled = !busy && marked.count > 1
            let reverseTitle = tr("reverse.order")
            reverse.toolTip = reverseTitle + "  ⌘R"
            reverse.setAccessibilityLabel(reverseTitle)
            preview.isEnabled = !busy && join
            let previewTitle =
                previewing ? tr("back.to.items") : tr("selection.preview")
            preview.toolTip = previewTitle + "  ⌘I"
            preview.setAccessibilityLabel(previewTitle)
            preview.contentTintColor = previewing ? .controlAccentColor : .secondaryLabelColor
            joinSeparator.isEnabled = !busy && (marked.isEmpty || join)
            joinSeparator.setAccessibilityLabel(tr("separator"))
            sequential.title = tr("one.by.one")
            sequential.toolTip = tr("start.with.the.first.selection.advance")
            sequential.isEnabled = !busy && !marked.isEmpty && !session.denied
        } else if let queue {
            cancel.title = tr("cancel.queue")
            let title = queue.changed(target) ? tr("continue.here") : (queue.atEnd ? tr("finish") : tr("next"))
            next.title =
                queue.collecting
                ? tr("finish.collecting") + "  \(queue.total)"
                : "\(title)  \(queue.progress)" + (!queue.changed(target) ? "  ⌘N" : "")
            next.isEnabled = !busy
            cancel.toolTip = tr("cancel.queue")
            cancel.setAccessibilityLabel(tr("cancel.queue"))
            if cancel.intrinsicContentSize.width + next.intrinsicContentSize.width + (back.isHidden ? 12 : 113) > 425 {
                cancel.title = tr("cancel")
            }
        }
    }

    @objc private func toggleSelectionMode() {
        guard session.pasteQueue == nil, scope == .main || scope == .history else { return }
        selecting.toggle()
        marked = []
        deferredKeys = nil
        userMoved = true
        updatePlaceholder()
        refresh(keep: true)
        panel.makeFirstResponder(search)
    }

    private func updatePlaceholder() {
        switch selecting ? .history : scope {
        case .main: search.placeholderString = tr("history.and.snippets")
        case .history: search.placeholderString = tr("search.history")
        case .snippets: search.placeholderString = tr("search.snippets")
        case .folder(let id): search.placeholderString = session.folders.first(where: { $0.id == id })?.displayName
        }
    }

    private func togglePin() {
        guard !loading, !previewing, results.indices.contains(selection), let clip = results[selection].clip,
            !clip.hidden, !session.readOnly
        else { return }
        userMoved = true
        session.setPinned(!clip.isPinned, captureID: clip.captureID)
    }

    private func toggleMark(at index: Int) {
        guard !loading, !previewing, selecting, !session.pendingPaste, results.indices.contains(index),
            let clip = results[index].clip, clip.canGroup(session.prefs)
        else { return }
        if let position = ranks[clip.captureID] {
            marked.remove(at: position - 1)
        } else {
            marked.append(clip.captureID)
        }
        move(to: index, manual: true)
        redrawMarks()
    }

    private func moveMark(_ direction: Int) {
        guard !previewing, results.indices.contains(selection), let id = results[selection].clip?.captureID,
            let rank = ranks[id], marked.indices.contains(rank - 1 + direction)
        else { return }
        marked.swapAt(rank - 1, rank - 1 + direction)
        redrawMarks()
    }

    @objc private func reverseOrder() {
        marked.reverse()
        redrawMarks()
    }

    @objc private func changeSeparator() {
        closePreview()
        updateFooter()
        panel.makeFirstResponder(search)
    }

    private func redrawMarks() {
        closePreview()
        table.reloadData(forRowIndexes: IndexSet(integersIn: results.indices), columnIndexes: [0])
        updateFooter()
        panel.makeFirstResponder(search)
    }

    private func closePreview() {
        guard previewing else { return }
        previewScroll.isHidden = true
        previewText.string = ""
        scroll.isHidden = results.isEmpty
        empty.isHidden = !results.isEmpty
    }

    @objc private func togglePreview() {
        if previewing {
            changeSeparator()
            return
        }
        guard selecting, !loading, !session.pendingPaste, canJoin else { return }
        let version = searchRevision
        let ids = marked
        let join = separator
        session.previewBatch(ids, separator: join) { [weak self] text in
            guard let self, self.visible, self.selecting, self.searchRevision == version,
                self.marked == ids, self.separator == join
            else { return }
            self.scroll.isHidden = true
            self.empty.isHidden = true
            self.previewScroll.isHidden = false
            self.previewText.setAccessibilityLabel(tr("selection.preview"))
            self.previewText.string = text
            self.previewText.scrollToBeginningOfDocument(nil)
            self.updateFooter()
        }
    }

    private func merge(copyOnly: Bool) {
        guard selecting, !loading, !session.pendingPaste, !session.denied, canJoin else { return }
        let items = marked
        let join = separator
        let version = searchRevision
        session.join(items, separator: join, pid: target, copyOnly: copyOnly) { [weak self] in
            guard let self, self.visible, self.selecting, self.searchRevision == version,
                self.marked == items, self.separator == join
            else { return false }
            self.hide()
            return true
        }
    }

    @objc private func enqueue() {
        guard selecting, !loading, !session.pendingPaste, !session.denied, !marked.isEmpty else { return }
        let items = marked
        hide()
        session.startQueue(items, pid: target)
    }

    @objc private func advance() {
        guard !loading, !session.pendingPaste, session.pasteQueue != nil else { return }
        hide()
        if session.pasteQueue?.collecting == true {
            session.finishCollection()
            return
        }
        session.nextPaste(pid: target, confirmSwitch: true)
    }

    @objc private func queueAction(_ button: NSButton) {
        guard !loading, !session.pendingPaste else { return }
        hide()
        session.nextPaste(pid: target, step: button === back ? .back : (button === skip ? .skip : .repeatCurrent))
    }

    @objc private func cancelSequence() {
        session.cancelQueue()
        panel.makeFirstResponder(search)
        refresh(keep: true)
    }
}

extension SearchPanel {
    func setFilter(_ value: HistoryFilter) {
        filter = value
        deferredKeys = nil
        refresh(keep: true)
        panel.makeFirstResponder(search)
    }
    @objc private func showFilters() {
        let menu = filterMenu()
        menu.delegate = self
        menu.popUp(positioning: nil, at: .init(x: 0, y: more.bounds.height), in: more)
    }
    private func filterMenu() -> NSMenu {
        let root = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = root.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            item.submenu = menu
            return menu
        }
        func option(_ menu: NSMenu, _ title: String, _ value: HistoryFilter) {
            let item = menu.addItem(withTitle: title, action: #selector(applyCondition(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.state = value == filter ? .on : .off
        }
        let reset = tr("reset")
        let source = submenu(tr("application"))
        var state = filter
        state.source = nil
        option(source, reset, state)
        let sources = Set(session.history.filter { !$0.hidden }.map { $0.source ?? "" })
        for id in sources.sorted() {
            state.source = id
            var title = HistoryFilter.sourceTitle(id)
            if !id.isEmpty, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                title = url.deletingPathExtension().lastPathComponent + "  ·  " + id
            }
            option(source, title, state)
        }
        let kinds = submenu(tr("data.type"))
        state = filter
        state.kind = nil
        option(kinds, reset, state)
        for kind in Kind.allCases {
            state.kind = kind
            option(kinds, kind.name, state)
        }
        let dates = submenu(tr("copy.date"))
        state = filter
        state.period = nil
        option(dates, reset, state)
        for period in [CopyPeriod.today, .yesterday, .week] {
            state.period = period
            option(dates, period.title, state)
        }
        let custom = dates.addItem(withTitle: tr("date.range"), action: #selector(customDates), keyEquivalent: "")
        custom.target = self
        if case .custom = filter.period { custom.state = .on }
        state = filter
        state.pinnedOnly.toggle()
        option(root, tr("pinned.only"), state)
        root.items.last?.state = filter.pinnedOnly ? .on : .off
        root.addItem(.separator())
        option(root, tr("reset.all"), HistoryFilter())
        return root
    }
    @objc private func applyCondition(_ item: NSMenuItem) {
        if let value = item.representedObject as? HistoryFilter { setFilter(value) }
    }
    @objc private func customDates() {
        let alert = NSAlert()
        alert.messageText = tr("copy.date")
        let first = NSDatePicker()
        let last = NSDatePicker()
        for picker in [first, last] {
            picker.locale = Language.locale
            picker.datePickerElements = .yearMonthDay
            picker.dateValue = Date()
            picker.sizeToFit()
        }
        first.setAccessibilityLabel(tr("start"))
        last.setAccessibilityLabel(tr("end"))
        if case .custom(let a, let b) = filter.period {
            first.dateValue = a
            last.dateValue = b
        }
        let dates = NSStackView(views: [first, NSTextField(labelWithString: "–"), last])
        dates.frame.size = dates.fittingSize
        alert.accessoryView = dates
        alert.addButton(withTitle: tr("apply"))
        alert.addButton(withTitle: tr("cancel")).keyEquivalent = "\u{1B}"
        menuOpen = true
        defer { menuOpen = false }
        let result = alert.runModal()
        guard visible, !session.protectedSession else { return }
        panel.makeKeyAndOrderFront(nil)
        if result == .alertFirstButtonReturn {
            filter.period = .custom(first.dateValue, last.dateValue)
            setFilter(filter)
        }
    }
}
