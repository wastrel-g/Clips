import AppKit
import Combine

func symbol(_ name: String, label: String? = nil, size: CGFloat = 14) -> NSImage? {
    NSImage(systemSymbolName: name, accessibilityDescription: label)?
        .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
}

extension NSMenuItem {
    func show(_ icon: NSImage?) {
        image = icon
        #if compiler(>=6.4)
            if #available(macOS 27, *), icon != nil { preferredImageVisibility = .visible }
        #endif
    }
}

extension Clip {
    func art(_ p: Preferences, popup: Bool) -> NSImage? {
        if let thumb = thumbnail, p.thumbnails, !hidden, let dimensions = Media.thumbnailSize(thumb) {
            let width = dimensions.width
            let height = dimensions.height
            let frame = NSSize(
                width: popup ? min(36, CGFloat(p.thumbWidth)) : CGFloat(p.thumbWidth),
                height: popup ? min(24, CGFloat(p.thumbHeight)) : CGFloat(p.thumbHeight))
            let ratio = min(frame.width / width, frame.height / height)
            let size = NSSize(width: max(1, floor(width * ratio)), height: max(1, floor(height * ratio)))
            return NSImage(size: size, flipped: false) { rect in
                autoreleasepool {
                    guard let context = NSGraphicsContext.current?.cgContext,
                        let image = Media.menuThumbnail(thumb)
                    else { return false }
                    NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).addClip()
                    context.draw(image, in: rect)
                    return true
                }
            }
        }
        if !hidden, let color = Swatch.parse(title, prefs: p) {
            return NSImage(size: NSSize(width: 17, height: 17), flipped: false) { rect in
                let swatch = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
                color.setFill()
                swatch.fill()
                NSColor.labelColor.withAlphaComponent(0.22).setStroke()
                swatch.lineWidth = 0.6
                swatch.stroke()
                return true
            }
        }
        return p.icons ? symbol(icon, label: kind.name, size: popup ? 14 : CGFloat(p.menuIconSize)) : nil
    }
}

struct Row: Sendable {
    let pick: Pick
    let title: String
    let secondary: String?
    let content: String?
    let clip: Clip?
    let number: Int?
    let tipLength: Int
    let words: SearchWords
    var tip: String? {
        guard tipLength > 0, let content, !content.isEmpty else { return nil }
        if let match = excerpt { return match }
        return content.clipped(tipLength)
    }
    /// Built only for cells actually requested by AppKit.
    var excerpt: String? {
        guard !words.parts.isEmpty, clip?.hidden != true else { return nil }
        let candidates: [String?] = [content, clip?.address, clip?.indexedText, clip?.recognized, clip?.source]
        for word in words.parts {
            if title.localizedStandardContains(word.text) { continue }
            for case let text? in candidates {
                guard
                    let range = text.range(
                        of: word.text, options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive])
                else { continue }
                let start = text.index(range.lowerBound, offsetBy: -16, limitedBy: text.startIndex) ?? text.startIndex
                let end = text.index(range.upperBound, offsetBy: 44, limitedBy: text.endIndex) ?? text.endIndex
                let part = String(text[start..<end]).split(whereSeparator: \.isNewline).joined(separator: " ")
                return (start == text.startIndex ? "" : "…") + part + (end == text.endIndex ? "" : "…")
            }
        }
        return nil
    }
    func image(_ p: Preferences, popup: Bool) -> NSImage? {
        if let clip { return clip.art(p, popup: popup) }
        return p.icons ? symbol("doc.text", size: popup ? 14 : CGFloat(p.menuIconSize)) : nil
    }
}
extension String {
    func clipped(_ length: Int) -> String {
        guard length > 0 else { return "" }
        guard utf8.count > length else { return self }
        let piece = prefix(length)
        if piece.endIndex == endIndex { return self }
        let visible = piece.dropLast()
        var result = String()
        result.reserveCapacity(visible.utf8.count + 3)
        result.append(contentsOf: visible)
        result.append("…")
        return result
    }
}

extension SearchWords {
    func outside(_ folder: String) -> [Word] {
        parts.filter { !folder.localizedStandardContains($0.text) }
    }
}

extension Snippet {
    static let longTextBytes = 384
    func matches(_ remaining: [SearchWords.Word], index: Data?) -> Bool {
        remaining.allSatisfy { word in
            if name.localizedStandardContains(word.text) { return true }
            if let index {
                let candidate = index.containsSearchBytes(word.folded)
                if text.utf8.count > Self.longTextBytes { return candidate }
                // Short snippets use the same localized comparison as small libraries.
                // Folding alone can match only part of a composed character.
                if word.canPrefilter && !candidate && !index.isEmpty && !word.folded.isEmpty { return false }
            }
            return text.localizedStandardContains(word.text)
        }
    }
}

struct SearchSnapshot: Sendable {
    let history: [Clip]
    let folders: [Folder]
    let snippetIndex: [UUID: Data]
    let prefs: Preferences
    func rows(_ scope: Scope, matching query: String = "", extended: Set<UUID> = [], pinsFirst: Bool = true) -> [Row] {
        let words = SearchWords(query)
        let p = prefs
        let tips = p.tooltips ? p.tipLength : 0
        var clips = [Row]()
        if scope == .main || scope == .history {
            var ordered = history
            if pinsFirst && history.contains(where: \.isPinned) {
                let pins = history.filter(\.isPinned).sorted {
                    ($0.pinnedAt ?? .distantPast) > ($1.pinnedAt ?? .distantPast)
                }
                ordered = pins + history.filter { !$0.isPinned }
            }
            let fullMatch = extended.isEmpty ? nil : tr("search.full.match")
            var kinds = [Kind: [SearchWords.Word]]()
            var lastKind: Kind?
            var terms: [SearchWords.Word] = []
            clips.reserveCapacity(ordered.count)
            for clip in ordered {
                if Task.isCancelled { return [] }
                let inTail = fullMatch != nil && !clip.hidden && extended.contains(clip.id)
                if !inTail && !words.parts.isEmpty {
                    if clip.kind != lastKind {
                        lastKind = clip.kind
                        terms = words.terms(for: clip.kind, cache: &kinds)
                    }
                    guard clip.matchesTerms(terms) else { continue }
                }
                let text = clip.hidden ? nil : clip.title
                clips.append(
                    Row(
                        pick: .history(clip.id), title: clip.displayTitle(p.titleLength),
                        secondary: inTail ? fullMatch : ((clip.objectCount ?? 0) > 1 ? clip.typeLabel : nil),
                        content: text, clip: clip,
                        number: clips.count + (p.startZero ? 0 : 1), tipLength: tips, words: words))
            }
        }
        var snippets = [Row]()
        if scope != .history {
            let tree = FolderTree(folders)
            var scopeIDs: Set<UUID>?
            if case .folder(let id) = scope { scopeIDs = tree.descendants(of: id) }
            for folder in tree.ordered where tree.active.contains(folder.id) {
                if let scopeIDs, !scopeIDs.contains(folder.id) { continue }
                let title = tree.paths[folder.id] ?? folder.displayName
                let needs = words.outside(title)
                for item in folder.snippets where item.enabled && !item.text.isEmpty {
                    if Task.isCancelled { return [] }
                    guard needs.isEmpty || item.matches(needs, index: snippetIndex[item.id]) else { continue }
                    let name = item.name.isEmpty ? tr("untitled") : item.name
                    snippets.append(
                        Row(
                            pick: .snippet(item.id), title: name.clipped(p.titleLength), secondary: title,
                            content: item.text, clip: nil,
                            number: scope == .main ? nil : snippets.count + (p.startZero ? 0 : 1), tipLength: tips,
                            words: words))
                }
            }
        }
        if snippets.isEmpty { return clips }
        if clips.isEmpty { return snippets }
        return p.snippetsFirst ? snippets + clips : clips + snippets
    }
}
extension Session {
    var snapshot: SearchSnapshot {
        SearchSnapshot(history: history, folders: folders, snippetIndex: snippetIndex, prefs: prefs)
    }
    func rows(_ scope: Scope, matching query: String = "") -> [Row] { snapshot.rows(scope, matching: query) }
}

@MainActor
final class Menus: NSObject, NSMenuDelegate {
    private let session: Session
    private var pid: pid_t?
    private var held: NSEvent.ModifierFlags = []
    private var keyObserver: Any?
    private var icon: NSStatusItem?
    private var tracking: NSMenu?
    var isTracking: Bool { tracking != nil }
    private let statusMenu = NSMenu()
    private var historyMenu: NSMenu?
    private var changes: AnyCancellable?
    init(_ session: Session) {
        self.session = session
        super.init()
        statusMenu.delegate = self
        statusMenu.autoenablesItems = false
    }

    func update() {
        let p = session.prefs
        if p.icon == .hidden && session.pasteQueue == nil && session.hotKeys?.isActive("settings") == true {
            if let icon {
                NSStatusBar.system.removeStatusItem(icon)
                self.icon = nil
            }
            return
        }
        if icon == nil {
            icon = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            icon?.button?.target = self
            icon?.button?.action = #selector(showStatus)
            icon?.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        let name: String
        if session.pasteQueue?.collecting == true {
            name = "record.circle"
        } else if session.blocked {
            name = "pause.circle"
        } else if session.statusText != nil || !session.keyErrors.isEmpty {
            name = "exclamationmark.circle"
        } else {
            name = p.icon == .normal ? "doc.on.clipboard" : "doc.on.clipboard.fill"
        }
        icon?.button?.image = symbol(name, label: "Clips", size: 15)
        icon?.button?.title = session.pasteQueue.map { $0.collecting ? " \($0.total)" : " " + $0.progress } ?? ""
        icon?.button?.toolTip =
            session.statusText ?? (session.blocked ? tr("recording.paused") : "Clips")
        if let queue = session.pasteQueue, queue.collecting {
            icon?.button?.toolTip = tr("collecting") + " · \(queue.total)"
        }
        icon?.button?.setAccessibilityLabel(icon?.button?.toolTip ?? "Clips")
    }

    @objc private func showStatus() {
        let origin = session.target
        held = []
        session.updatePermissions()
        session.poll()
        session.afterCapture { [weak self] in
            guard let self, let button = self.icon?.button, self.session.target == origin else { return }
            self.pid = origin
            self.populate(self.statusMenu, .main)
            button.highlight(true)
            self.tracking = self.statusMenu
            defer {
                button.highlight(false)
                self.tracking = nil
            }
            self.statusMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 2), in: button)
        }
    }
    func menuDidClose(_ menu: NSMenu) {
        if menu === statusMenu {
            DispatchQueue.main.async { [weak self] in self?.statusMenu.removeAllItems() }
        }
    }
    func cancel() {
        tracking?.cancelTracking()
        statusMenu.cancelTracking()
    }

    func show(_ scope: Scope, shortcut: KeyChord?) {
        let origin = session.target
        session.afterCapture { [weak self] in
            guard let self, self.session.target == origin else { return }
            self.openMenu(scope, shortcut: shortcut)
        }
    }
    private func openMenu(_ scope: Scope, shortcut: KeyChord?) {
        if tracking != nil {
            cancel()
            return
        }
        pid = session.target
        held = NSEvent.modifierFlags.intersection(shortcut?.modifiers ?? [])
        keyObserver = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.held.formIntersection(event.modifierFlags)
            return event
        }
        defer {
            if let keyObserver { NSEvent.removeMonitor(keyObserver) }
            keyObserver = nil
            held = []
            tracking = nil
        }
        let menu = commandMenu(scope)
        tracking = menu
        let first =
            session.prefs.firstSelected
            ? menu.items.first(where: { $0.isEnabled && ($0.representedObject is Pick || $0.submenu != nil) }) : nil
        menu.popUp(positioning: first, at: NSEvent.mouseLocation, in: nil)
    }

    // Reuse a short, unchanged history only while its session is active.
    // Invalidate before any published mutation, including a lock, policy
    // change, asynchronous thumbnail or switch to temporary history.
    func commandMenu(_ scope: Scope) -> NSMenu {
        let eligible =
            scope == .history && session.pasteQueue == nil && !session.blocked && !session.pendingPaste
            && session.capturePending == 0 && !session.memoryOnly && session.history.count <= 100
            && !session.history.contains(where: { $0.hidden })
        if eligible, let historyMenu { return historyMenu }
        let menu = NSMenu()
        if eligible {
            changes = session.objectWillChange.prefix(1).sink { [weak self] _ in
                self?.historyMenu = nil
            }
            historyMenu = menu
        }
        populate(menu, scope)
        return menu
    }

    func populate(_ menu: NSMenu, _ scope: Scope) {
        menu.userInterfaceLayoutDirection = Language.rtl ? .rightToLeft : .leftToRight
        let p = session.prefs
        menu.removeAllItems()
        menu.autoenablesItems = false
        if session.capturePending > 0 || session.pendingPaste {
            header(tr("please.wait"), in: menu)
            return
        }
        if session.protectedSession {
            header(tr("clips.is.paused"), in: menu)
            return
        }
        if scope == .main || scope == .history, let queue = session.pasteQueue {
            if queue.collecting {
                command("finishCollection", tr("finish.collecting") + "  \(queue.total)", "stop.circle", to: menu)
            } else {
                let changed = queue.changed(pid)
                let title = changed ? tr("continue.here") : (queue.atEnd ? tr("finish") : tr("next"))
                command(changed ? "continuePaste" : "nextPaste", "\(title)  \(queue.progress)", "forward.end", to: menu)
                command("queueBack", tr("back"), "backward.end", to: menu).isEnabled = !changed && queue.position > 0
                command("queueRepeat", tr("repeat"), "repeat", to: menu).isEnabled = !changed
                command("queueSkip", tr("skip"), "forward", to: menu).isEnabled = !changed
            }
            command("cancelQueue", tr("cancel.queue"), "xmark.circle", to: menu)
            menu.addItem(.separator())
        }
        if scope == .main {
            if session.canUndoDeletion {
                command(
                    "undoDeletion", tr("undo.deletion"), "arrow.uturn.backward", to: menu)
            }
            if session.pendingRemoval != nil {
                command(
                    "confirmRemoval", tr("delete.pasted.item"), "trash", to: menu)
            }
            if session.writeProblem != nil {
                command("retryCapture", tr("retry.saving"), "arrow.clockwise", to: menu)
            }
            if session.denied {
                command(
                    "general", tr("clipboard.access.denied"), "lock", to: menu)
            } else if let notice = session.statusText {
                let item = command("dismiss", notice.shortened(54), "exclamationmark.circle", to: menu)
                item.toolTip = notice
            } else if !session.keyErrors.isEmpty {
                command(
                    "keySettings", tr("review.shortcuts"), "keyboard", to: menu)
            }
            command("search", tr("search"), "magnifyingglass", to: menu)
            if session.recordingPaused {
                command("pause", tr("resume.recording"), "play", to: menu)
            }
            menu.addItem(.separator())
        }
        if scope == .snippets || scope == .main && p.snippetsFirst { addSnippets(menu) }
        if scope == .main || scope == .history {
            if p.snippetsFirst && scope == .main { menu.addItem(.separator()) }
            addHistory(menu)
            if !p.snippetsFirst && scope == .main {
                menu.addItem(.separator())
                addSnippets(menu)
            }
        }
        if case .folder(let id) = scope {
            if let folder = session.folders.first(where: { $0.id == id }),
                FolderTree(session.folders).active.contains(id)
            {
                header(folder.displayName, in: menu)
                for row in session.rows(scope) { addRow(row, to: menu) }
            }
        }
        if scope == .main || scope == .snippets {
            command("edit", tr("edit.snippets"), "square.and.pencil", to: menu)
        }
        if scope == .main || scope == .history {
            menu.addItem(.separator())
            if session.pasteQueue == nil, !session.blocked {
                command("collect", tr("collect.into.queue"), "record.circle", to: menu)
            }
            if session.pasteQueue == nil, !session.history.isEmpty {
                command("selectMany", tr("select.multiple"), "checklist", to: menu)
            }
            if !session.recordingPaused {
                menu.addItem(pauseItem())
            } else if scope == .history {
                command("pause", tr("resume.recording"), "play", to: menu)
            }
            if p.clearMenu {
                let clear = command("clear", tr("action.clear.history"), "trash", to: menu)
                clear.isEnabled = !session.history.isEmpty && !session.readOnly
            }
        }
        if scope == .main {
            menu.addItem(.separator())
            let settings = command("settings", tr("settings"), "gearshape", to: menu)
            settings.keyEquivalent = ","
            command("quit", tr("quit.clips"), "power", to: menu).keyEquivalent = "q"
        }
    }
    func pauseItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: tr("pause.recording"), action: nil, keyEquivalent: "")
        if session.prefs.icons { item.show(symbol("pause")) }
        let sub = NSMenu()
        command("5m", tr("for.5.minutes"), nil, to: sub)
        command("15m", tr("for.15.minutes"), nil, to: sub)
        command("1h", tr("for.one.hour"), nil, to: sub)
        sub.addItem(.separator())
        command("pause", tr("until.resumed"), nil, to: sub)
        item.submenu = sub
        return item
    }
    private func header(_ title: String, in menu: NSMenu) {
        if #available(macOS 14, *) {
            menu.addItem(.sectionHeader(title: title))
        } else {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
    }
    private final class DeferredMenu: NSMenu {
        var pending: ArraySlice<Row> = []
    }
    private func deferRows(_ rows: ArraySlice<Row>, title: String) -> NSMenu {
        let p = session.prefs
        let sub = DeferredMenu(title: title)
        sub.autoenablesItems = false
        // AppKit can resolve a numeric key equivalent without ever opening the submenu.
        // Ten is also the default page size. Building every "small" page eagerly
        // decodes hundreds of invisible thumbnails in a long history.
        let numbered = rows.prefix {
            p.numericShortcuts && p.numbers && ($0.number ?? 11) < (p.startZero ? 10 : 11)
        }
        let longHistory = rows.first?.clip != nil && session.history.count > 100
        let immediate = rows.count <= 10 && (!longHistory || !numbered.isEmpty) ? rows : numbered
        for row in immediate { addRow(row, to: sub) }
        if immediate.count < rows.count {
            sub.pending = rows.dropFirst(immediate.count)
            sub.delegate = self
            if immediate.isEmpty { sub.addItem(NSMenuItem(title: "…", action: nil, keyEquivalent: "")) }
        }
        return sub
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.userInterfaceLayoutDirection = Language.rtl ? .rightToLeft : .leftToRight
        guard let sub = menu as? DeferredMenu, !sub.pending.isEmpty else { return }
        let rows = sub.pending
        sub.pending = []
        if sub.items.first?.title == "…", sub.items.first?.representedObject == nil { sub.removeItem(at: 0) }
        for row in rows { addRow(row, to: sub) }
    }
    private func addHistory(_ menu: NSMenu) {
        let rows = session.rows(.history)
        let pins = rows.prefix { $0.clip?.isPinned == true }
        if !pins.isEmpty {
            header(tr("pinned"), in: menu)
            addHistoryRows(pins, to: menu)
            if pins.count == rows.count { return }
        }
        header(
            rows.isEmpty ? tr("history.is.empty") : tr("history"), in: menu)
        addHistoryRows(rows.dropFirst(pins.count), to: menu)
    }
    private func addHistoryRows(_ rows: ArraySlice<Row>, to menu: NSMenu) {
        let p = session.prefs
        for row in rows.prefix(p.inlineCount) { addRow(row, to: menu) }
        var start = rows.startIndex + p.inlineCount
        while start < rows.endIndex {
            let end = min(start + p.folderSize, rows.endIndex)
            let offset = p.startZero ? 0 : 1
            let title = tr("menu.range", start + offset, end - 1 + offset)
            let group = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            if p.icons { group.show(symbol("folder", size: CGFloat(p.menuIconSize))) }
            group.submenu = deferRows(rows[start..<end], title: title)
            menu.addItem(group)
            start = end
        }
    }
    private func addSnippets(_ menu: NSMenu) {
        let tree = FolderTree(session.folders)
        func group(_ folder: Folder) -> NSMenuItem? {
            guard tree.active.contains(folder.id) else { return nil }
            let children = (tree.children[folder.id] ?? []).compactMap(group)
            var leaf = folder
            leaf.parentID = nil
            let rows = SearchSnapshot(history: [], folders: [leaf], snippetIndex: [:], prefs: session.prefs)
                .rows(.snippets)
            guard !rows.isEmpty || !children.isEmpty else { return nil }
            let sub = deferRows(rows[...], title: folder.displayName)
            for child in children { sub.addItem(child) }
            let item = NSMenuItem(title: folder.displayName, action: nil, keyEquivalent: "")
            if session.prefs.icons { item.show(symbol("folder", size: CGFloat(session.prefs.menuIconSize))) }
            item.submenu = sub
            return item
        }
        let roots = (tree.children[nil] ?? []).compactMap(group)
        if !roots.isEmpty { header(tr("snippets"), in: menu) }
        for item in roots { menu.addItem(item) }
    }
    private func addRow(_ row: Row, to menu: NSMenu) {
        let p = session.prefs
        let prefix = p.numbers ? (row.number.map { "\($0)    " } ?? "") : ""
        let item = NSMenuItem(title: prefix + row.title, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = row.pick
        if let n = row.number, p.numbers, p.numericShortcuts, n < (p.startZero ? 10 : 11) {
            item.keyEquivalent = String(n % 10)
            item.keyEquivalentModifierMask = []
        }
        item.toolTip = row.tip
        item.show(row.image(p, popup: false))
        menu.addItem(item)
    }
    @discardableResult
    func command(_ id: String, _ title: String, _ icon: String?, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(handle(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = id
        if let icon, session.prefs.icons { item.show(symbol(icon, size: CGFloat(session.prefs.menuIconSize))) }
        menu.addItem(item)
        return item
    }
    @objc private func handle(_ item: NSMenuItem) {
        guard let key = item.representedObject as? String else { return }
        let origin = pid
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if ["continuePaste", "nextPaste", "queueBack", "queueRepeat", "queueSkip"].contains(key) {
                guard origin == self.session.target else {
                    self.session.report(Issue.target)
                    return
                }
                self.session.updatePermissions()
                self.session.poll()
                let steps: [String: QueueStep] = [
                    "queueBack": .back, "queueRepeat": .repeatCurrent, "queueSkip": .skip,
                ]
                self.session.nextPaste(pid: origin, confirmSwitch: key == "continuePaste", step: steps[key] ?? .next)
            } else {
                self.session.command?(key)
            }
        }
    }
    @objc private func choose(_ item: NSMenuItem) {
        guard let pick = item.representedObject as? Pick else { return }
        let flags = NSEvent.modifierFlags.subtracting(held).keyMods
        let origin = pid
        DispatchQueue.main.async { [weak self] in self?.session.select(pick, keys: flags, pid: origin) }
    }
}
