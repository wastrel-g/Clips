import AppKit
import Combine
import SwiftUI

typealias LocalState<Value> = SwiftUI.State<Value>

extension NSApplication {
    func bringClipsForward() {
        if #available(macOS 14, *) { activate() } else { activate(ignoringOtherApps: true) }
    }
}

enum SettingsPane: String, CaseIterable {
    case general, history, menu, types, privacy, shortcuts, about
    var title: String {
        switch self {
        case .general: return tr("general")
        case .history: return tr("history")
        case .menu: return tr("menu")
        case .types: return tr("formats")
        case .privacy: return tr("privacy")
        case .shortcuts: return tr("shortcuts")
        case .about: return tr("about")
        }
    }
    var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .history: return "clock"
        case .menu: return "menubar.rectangle"
        case .types: return "doc.on.doc"
        case .privacy: return "hand.raised"
        case .shortcuts: return "keyboard"
        case .about: return "info.circle"
        }
    }
    var id: NSToolbarItem.Identifier { .init(rawValue) }
}

@MainActor
final class SettingsWindow: NSObject, NSToolbarDelegate {
    static let minimumWidth: CGFloat = 605
    let window = NSWindow(
        contentRect: .init(x: 0, y: 0, width: 636, height: 548),
        styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    private let session: Session
    // AppKit mirrors insertions and removals between all toolbars sharing an
    // identifier. Another session may be showing a different reading order.
    private let toolbar = NSToolbar(identifier: .init("ClipsSettings." + UUID().uuidString))
    private var pane: SettingsPane = .general
    private var language: Language
    init(_ session: Session) {
        self.session = session
        language = session.prefs.language
        super.init()
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .preference
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        window.toolbar = toolbar
        window.center()
        if !session.demo { window.setFrameAutosaveName("ClipsSettingsWindow") }
        select(.general)
    }
    func show(_ requested: SettingsPane? = nil) {
        session.updatePermissions()
        select(requested ?? pane)
        if !session.demo { NSApp.bringClipsForward() }
        window.makeKeyAndOrderFront(nil)
    }
    func refreshLanguage() {
        guard language != session.prefs.language else { return }
        language = session.prefs.language
        let order = toolbarDefaultItemIdentifiers(toolbar)
        if toolbar.items.map(\.itemIdentifier) != order {
            for i in toolbar.items.indices.reversed() { toolbar.removeItem(at: i) }
            for (i, id) in order.enumerated() { toolbar.insertItem(withItemIdentifier: id, at: i) }
            toolbar.selectedItemIdentifier = pane.id
        }
        for item in toolbar.items {
            if let p = SettingsPane(rawValue: item.itemIdentifier.rawValue) {
                item.image = symbol(p.symbolName, label: p.title, size: 19)
                item.label = p.title
                item.toolTip = p.title
            }
        }
        window.title = pane.title
    }
    private func select(_ p: SettingsPane) {
        pane = p
        toolbar.selectedItemIdentifier = p.id
        window.title = p.title
        let host = NSHostingView(
            rootView: SettingsView(session: session, pane: p)
                .frame(minWidth: Self.minimumWidth, maxWidth: 780, minHeight: 356, maxHeight: 850))
        host.sizingOptions = [.minSize, .maxSize]
        window.contentView = host
        let preferred: CGFloat
        switch p {
        case .general: preferred = session.showsPasteSettings ? 550 : 462
        case .about: preferred = 380
        case .menu: preferred = 705
        case .shortcuts: preferred = 698
        case .types: preferred = 580
        case .history: preferred = 530
        case .privacy: preferred = 584
        }
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        var rect = window.frame
        let oldTop = rect.maxY
        let chrome = max(0, rect.height - window.contentLayoutRect.height)
        rect.size.height = min(visible.height - 20, preferred + chrome)
        rect.origin.y = max(visible.minY + 8, min(visible.maxY - 8, oldTop) - rect.height)
        window.setFrame(
            rect, display: true,
            animate: window.isVisible && !session.demo && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.allCases.map(\.id)
    }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let items = toolbarAllowedItemIdentifiers(toolbar)
        return Language.rtl != (NSApp.userInterfaceLayoutDirection == .rightToLeft) ? Array(items.reversed()) : items
    }
    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }
    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let pane = SettingsPane(rawValue: id.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = pane.title
        item.toolTip = pane.title
        item.image = symbol(pane.symbolName, label: pane.title, size: 19)
        item.target = self
        item.action = #selector(selectItem(_:))
        item.isBordered = false
        return item
    }
    @objc private func selectItem(_ item: NSToolbarItem) {
        if let selected = SettingsPane(rawValue: item.itemIdentifier.rawValue) { select(selected) }
    }
}

private final class RecordButton: NSButton {
    var capture: ((KeyChord) -> Void)?
    weak var hotKeys: HotKeys?
    var labelText = "" { didSet { if monitor == nil { title = labelText } } }
    private var monitor: Any?
    override init(frame: NSRect) {
        super.init(frame: frame)
        bezelStyle = .rounded
        target = self
        action = #selector(toggle)
        font = .systemFont(ofSize: 13)
    }
    required init?(coder: NSCoder) { nil }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stop() }
        super.viewWillMove(toWindow: newWindow)
    }
    @objc private func toggle() {
        guard monitor == nil else {
            stop()
            return
        }
        title = tr("press.shortcut")
        hotKeys?.duringRecording = { [weak self] chord in
            self?.stop()
            self?.capture?(chord)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(stop), name: NSWindow.didResignKeyNotification, object: window)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) {
            [weak self] event in
            guard let self else { return event }
            guard event.type == .keyDown else {
                if event.window === self.window, self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                    return event
                }
                self.stop()
                return event
            }
            if event.keyCode == 53 {
                self.stop()
                return nil
            }
            let flags = event.modifierFlags.carbon
            guard flags & (KeyChord.cmd | KeyChord.ctrl | KeyChord.opt) != 0 else {
                NSSound.beep()
                return nil
            }
            self.stop()
            self.capture?(KeyChord(code: UInt32(event.keyCode), flags: flags))
            return nil
        }
    }
    @objc private func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        title = labelText
        hotKeys?.duringRecording = nil
    }
}

private struct KeyRecord: NSViewRepresentable {
    let label: String
    let purpose: String
    let capture: (KeyChord) -> Void
    let hotKeys: HotKeys?
    func makeNSView(context: Context) -> RecordButton { RecordButton(frame: .zero) }
    func updateNSView(_ view: RecordButton, context: Context) {
        view.setAccessibilityLabel(purpose)
        view.setAccessibilityValue(label)
        view.labelText = label
        view.capture = capture
        view.hotKeys = hotKeys
    }
}

struct ShortcutControl: View {
    @ObservedObject var session: Session
    let id: String
    let label: String
    @LocalState private var problem: String?
    var body: some View {
        let chord = session.shortcut(for: id)
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 5) {
                KeyRecord(
                    label: chord?.label ?? tr("record"), purpose: label, capture: { assign($0) },
                    hotKeys: session.hotKeys
                )
                .frame(width: 153, height: 25)

                Button {
                    assign(id == "settings" ? KeyChord.standard[id] : nil)
                } label: {
                    Image(systemName: id == "settings" ? "arrow.counterclockwise" : "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .disabled(
                    chord == nil || (id == "settings" && chord == KeyChord.standard[id] && session.keyErrors[id] == nil)
                )
                .opacity(
                    chord == nil || (id == "settings" && chord == KeyChord.standard[id] && session.keyErrors[id] == nil)
                        ? 0 : 1
                )
                .accessibilityLabel(
                    (id == "settings"
                        ? tr("shortcut.reset") : tr("clear.shortcut")) + " "
                        + label
                )
                .help(
                    id == "settings"
                        ? tr("shortcut.reset") : tr("clear.shortcut"))
            }
            if let error = problem ?? session.keyErrors[id] {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func assign(_ value: KeyChord?) {
        do {
            try session.setShortcut(id, chord: value)
            problem = nil
        } catch {
            if let value, let owner = session.shortcutOwner(value, except: id) {
                problem = tr("shortcut.in.use.by", owner)
            } else {
                problem = error.localizedDescription
            }
        }
    }
}

struct Quantity: View {
    let label: String
    @Binding var value: Int
    let limits: ClosedRange<Int>
    var unit = ""
    var body: some View {
        LabeledContent(label) {
            HStack(spacing: 6) {
                TextField(label, value: $value, format: .number.grouping(.never))
                    .labelsHidden().multilineTextAlignment(.trailing)
                    .frame(width: 65).textFieldStyle(.roundedBorder)
                Stepper(label, value: $value, in: limits).labelsHidden()
                if !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
            }
        }
    }
}
