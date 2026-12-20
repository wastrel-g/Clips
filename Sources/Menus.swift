import AppKit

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
        if let thumb = thumbnail, p.thumbnails, !hidden, let image = NSImage(data: thumb), image.size.height > 0,
            image.size.width > 0
        {
            let frame = NSSize(
                width: popup ? min(36, CGFloat(p.thumbWidth)) : CGFloat(p.thumbWidth),
                height: popup ? min(24, CGFloat(p.thumbHeight)) : CGFloat(p.thumbHeight))
            let ratio = min(frame.width / image.size.width, frame.height / image.size.height)
            let size = NSSize(
                width: max(1, floor(image.size.width * ratio)), height: max(1, floor(image.size.height * ratio)))
            return NSImage(size: size, flipped: false) { rect in
                NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).addClip()
                image.draw(in: rect)
                return true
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

struct Row {
    var pick: Pick
    var title: String
    var secondary: String?
    var tip: String?
    var clip: Clip?
    var number: Int?
    func image(_ p: Preferences, popup: Bool) -> NSImage? {
        if let clip { return clip.art(p, popup: popup) }
        return p.icons ? symbol("doc.text", size: popup ? 14 : CGFloat(p.menuIconSize)) : nil
    }
}

extension Session {
    func rows(_ scope: Scope, matching query: String = "") -> [Row] {
        let words = SearchWords(query)
        let showHistory = scope == .main || scope == .history
        let p = prefs
        var clips: [Row] = []
        if showHistory {
            for clip in history where clip.matches(words) {
                let tip =
                    p.tooltips && !clip.hidden && !clip.title.isEmpty ? String(clip.title.prefix(p.tipLength)) : nil
                let number = clips.count + (p.startZero ? 0 : 1)
                let title = clip.label.shortened(p.titleLength)
                clips.append(
                    Row(pick: .history(clip.id), title: title, secondary: nil, tip: tip, clip: clip, number: number))
            }
        }
        var snippets: [Row] = []
        if scope != .history {
            for folder in folders where folder.enabled {
                if case .folder(let id) = scope, folder.id != id { continue }
                for snippet in folder.snippets where snippet.enabled && !snippet.text.isEmpty {
                    if !words.parts.allSatisfy({ word in
                        if folder.name.localizedStandardContains(word.text)
                            || snippet.name.localizedStandardContains(word.text)
                        {
                            return true
                        }
                        if let index = snippetIndex[snippet.id] {
                            return !word.folded.isEmpty && index.range(of: word.folded) != nil
                        }
                        return snippet.text.localizedStandardContains(word.text)
                    }) {
                        continue
                    }
                    let name = snippet.name.isEmpty ? localized("Без названия", "Untitled") : snippet.name
                    let numbered = scope != .main ? snippets.count + (p.startZero ? 0 : 1) : nil
                    snippets.append(
                        Row(
                            pick: .snippet(snippet.id), title: name.shortened(p.titleLength), secondary: folder.name,
                            tip: p.tooltips ? String(snippet.text.prefix(p.tipLength)) : nil, clip: nil,
                            number: numbered))
                }
            }
        }
        return p.snippetsFirst ? snippets + clips : clips + snippets
    }
}

@MainActor
final class Menus: NSObject, NSMenuDelegate {
    private let session: Session
    private var pid: pid_t?
    private var held: NSEvent.ModifierFlags = []
    private var keyObserver: Any?
    private var icon: NSStatusItem?
    private var tracking: NSMenu?
    private let statusMenu = NSMenu()
    init(_ session: Session) {
        self.session = session
        super.init()
        statusMenu.delegate = self
        statusMenu.autoenablesItems = false
    }

    func update() {
        let p = session.prefs
        if p.icon == .hidden && session.hotKeys?.isActive("settings") == true {
            if let icon {
                NSStatusBar.system.removeStatusItem(icon)
                self.icon = nil
            }
            return
        }
        if icon == nil {
            icon = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            icon?.menu = statusMenu
        }
        let name: String
        if session.blocked {
            name = "pause.circle"
        } else if session.message != nil || !session.keyErrors.isEmpty {
            name = "exclamationmark.circle"
        } else {
            name = p.icon == .normal ? "doc.on.clipboard" : "doc.on.clipboard.fill"
        }
        icon?.button?.image = symbol(name, label: "Clips", size: 15)
        icon?.button?.toolTip =
            session.message ?? (session.blocked ? localized("Запись приостановлена", "Recording paused") : "Clips")
        icon?.button?.setAccessibilityLabel("Clips")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        pid = session.target
        held = []
        session.updatePermissions()
        session.poll()
        populate(menu, .main)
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
        let menu = NSMenu()
        populate(menu, scope)
        tracking = menu
        let first =
            session.prefs.firstSelected
            ? menu.items.first(where: { $0.isEnabled && ($0.representedObject is Pick || $0.submenu != nil) }) : nil
        menu.popUp(positioning: first, at: NSEvent.mouseLocation, in: nil)
    }

    func populate(_ menu: NSMenu, _ scope: Scope) {
        let p = session.prefs
        menu.removeAllItems()
        menu.autoenablesItems = false
        if session.protectedSession {
            header(localized("Clips приостановлен", "Clips is paused"), in: menu)
            return
        }
        if scope == .main {
            if session.denied {
                command(
                    "settings", localized("Нет доступа к буферу обмена", "Clipboard access denied"), "lock", to: menu)
            } else if let notice = session.message {
                let item = command("dismiss", notice.shortened(54), "exclamationmark.circle", to: menu)
                item.toolTip = notice
            } else if !session.keyErrors.isEmpty {
                command(
                    "keySettings", localized("Проверить сочетания клавиш", "Review shortcuts"), "keyboard", to: menu)
            }
            command("search", localized("Поиск", "Search"), "magnifyingglass", to: menu)
            if session.blocked && session.prefs.paused {
                command("pause", localized("Продолжить запись", "Resume recording"), "play", to: menu)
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
            if let folder = session.folders.first(where: { $0.id == id && $0.enabled }) {
                header(folder.name, in: menu)
                for row in session.rows(scope) { addRow(row, to: menu) }
            }
        }
        if scope == .main || scope == .snippets {
            command("edit", localized("Изменить шаблоны", "Edit snippets"), "square.and.pencil", to: menu)
        }
        if scope == .main || scope == .history {
            menu.addItem(.separator())
            if !p.paused {
                menu.addItem(pauseItem())
            } else if scope == .history {
                command("pause", localized("Продолжить запись", "Resume recording"), "play", to: menu)
            }
            if p.clearMenu {
                let clear = command("clear", localized("Очистить историю", "Clear history"), "trash", to: menu)
                clear.isEnabled = !session.history.isEmpty
            }
        }
        if scope == .main {
            menu.addItem(.separator())
            let settings = command("settings", localized("Настройки", "Settings"), "gearshape", to: menu)
            settings.keyEquivalent = ","
            command("quit", localized("Завершить Clips", "Quit Clips"), "power", to: menu).keyEquivalent = "q"
        }
    }
    func pauseItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: localized("Приостановить запись", "Pause recording"), action: nil, keyEquivalent: "")
        if session.prefs.icons { item.show(symbol("pause")) }
        let sub = NSMenu()
        command("5m", localized("На 5 минут", "For 5 minutes"), nil, to: sub)
        command("15m", localized("На 15 минут", "For 15 minutes"), nil, to: sub)
        command("1h", localized("На час", "For one hour"), nil, to: sub)
        sub.addItem(.separator())
        command("pause", localized("До возобновления", "Until resumed"), nil, to: sub)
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
    private func addHistory(_ menu: NSMenu) {
        let rows = session.rows(.history)
        let p = session.prefs
        header(
            rows.isEmpty ? localized("История пуста", "History is empty") : localized("История", "History"), in: menu)
        for row in rows.prefix(p.inlineCount) { addRow(row, to: menu) }
        var start = p.inlineCount
        while start < rows.count {
            let end = min(start + p.folderSize, rows.count)
            let offset = p.startZero ? 0 : 1
            let title = localized(
                "С \(start + offset) по \(end - 1 + offset)", "From \(start + offset) to \(end - 1 + offset)")
            let group = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            if p.icons { group.show(symbol("folder", size: CGFloat(p.menuIconSize))) }
            let sub = NSMenu(title: title)
            sub.autoenablesItems = false
            for row in rows[start..<end] { addRow(row, to: sub) }
            group.submenu = sub
            menu.addItem(group)
            start = end
        }
    }
    private func addSnippets(_ menu: NSMenu) {
        var showed = false
        for folder in session.folders where folder.enabled {
            let rows = session.rows(.folder(folder.id))
            guard !rows.isEmpty else { continue }
            if !showed {
                header(localized("Шаблоны", "Snippets"), in: menu)
                showed = true
            }
            let sub = NSMenu(title: folder.name)
            sub.autoenablesItems = false
            for row in rows { addRow(row, to: sub) }
            let group = NSMenuItem(title: folder.name, action: nil, keyEquivalent: "")
            if session.prefs.icons { group.show(symbol("folder", size: CGFloat(session.prefs.menuIconSize))) }
            group.submenu = sub
            menu.addItem(group)
        }
    }
    private func addRow(_ row: Row, to menu: NSMenu) {
        let p = session.prefs
        let prefix = p.numbers ? (row.number.map { "\($0)    " } ?? "") : ""
        let item = NSMenuItem(title: prefix + row.title, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = row.pick
        if let n = row.number, p.numericShortcuts, n < (p.startZero ? 10 : 11) {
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
        DispatchQueue.main.async { [weak self] in self?.session.command?(key) }
    }
    @objc private func choose(_ item: NSMenuItem) {
        guard let pick = item.representedObject as? Pick else { return }
        let flags = NSEvent.modifierFlags.subtracting(held).keyMods
        let origin = pid
        DispatchQueue.main.async { [weak self] in self?.session.select(pick, keys: flags, pid: origin) }
    }
}
