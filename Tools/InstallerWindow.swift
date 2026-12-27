import AppKit

private typealias Design = InstallerDesign

// The drag is internal to this window. No temporary file or pasteboard contents are exposed.
private final class AppTile: NSImageView {
    weak var folder: FolderTarget?
    private var start: NSPoint?
    private var ghost: NSImageView?

    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() {
        if folder?.isEnabled == true { addCursorRect(bounds, cursor: .openHand) }
    }
    override func mouseDown(with event: NSEvent) {
        cancelDrag()
        guard folder?.isEnabled == true else { return }
        start = event.locationInWindow
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start, let folder, folder.isEnabled else { return }
        let point = event.locationInWindow
        let dx = point.x - start.x
        let dy = point.y - start.y
        if ghost == nil {
            guard hypot(dx, dy) >= 3 else { return }
            let copy = NSImageView(frame: frame)
            copy.image = image
            copy.imageScaling = imageScaling
            copy.alphaValue = 0.90
            copy.setAccessibilityElement(false)
            superview?.addSubview(copy, positioned: .above, relativeTo: nil)
            ghost = copy
            alphaValue = 0.22
            NSCursor.closedHand.push()
        }
        ghost?.frame = frame.offsetBy(dx: dx, dy: dy)
        folder.highlightDrop(at: point)
    }
    override func mouseUp(with event: NSEvent) {
        let install = start != nil && folder?.containsDrop(event.locationInWindow) == true
        cancelDrag()
        if install { folder?.performClick(nil) }
    }
    @discardableResult func cancelDrag() -> Bool {
        guard start != nil else { return false }
        start = nil
        if let ghost {
            ghost.removeFromSuperview()
            self.ghost = nil
            NSCursor.pop()
        }
        alphaValue = 1
        folder?.highlightDrop(at: nil)
        return true
    }
}

private final class FolderTarget: NSButton {
    func containsDrop(_ point: NSPoint) -> Bool {
        isEnabled && !isHidden && bounds.insetBy(dx: -6, dy: -6).contains(convert(point, from: nil))
    }
    func highlightDrop(at point: NSPoint?) {
        layer?.backgroundColor =
            point.map(containsDrop) == true
            ? NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor : nil
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

private final class InstallerSurface: NSView {
    var showArrow = true { didSet { needsDisplay = true } }
    override var mouseDownCanMoveWindow: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        // The wave leaves a clear patch for the credit on the trailing edge.
        if Language.rtl {
            context.translateBy(x: bounds.width, y: 0)
            context.scaleBy(x: -1, y: 1)
        }
        Design.wave(context)
        if showArrow { Design.arrow() }
    }
}

private final class CompactWindow: NSWindow {
    weak var tile: AppTile?
    override func cancelOperation(_ sender: Any?) {
        if tile?.cancelDrag() != true { performClose(nil) }
    }
}

@main
enum InstallClips {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = InstallController()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class InstallController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let size = NSSize(width: Design.width, height: Design.height)
    private let surface = InstallerSurface(frame: .zero)
    private let heading = NSTextField(labelWithString: Design.heading)
    private let hint = NSTextField(labelWithString: Design.hint)
    private let credit = NSTextField(labelWithString: Design.caption)
    private let source = AppTile()
    private let target = FolderTarget()
    private let sourceTitle = NSTextField(labelWithString: "Clips")
    private let targetTitle = NSTextField(labelWithString: tr("applications"))
    private let spinner = NSProgressIndicator()
    private let launch = NSButton()
    private let reveal = NSButton()
    private(set) var busy = false
    private(set) var installed: URL?
    private(set) var window: NSWindow!
    #if INSTALLER_TEST
        var checkStage = "prepare"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ClipsQA-" + UUID().uuidString, isDirectory: true)
        var destination: URL { root.appendingPathComponent("Applications", isDirectory: true) }
        var home: URL { root.appendingPathComponent("Home", isDirectory: true) }
    #else
        let destination = InstallPayload.applications
        let home = FileManager.default.homeDirectoryForCurrentUser
    #endif

    func displayPath(_ url: URL) -> String {
        if url.deletingLastPathComponent() == home.appendingPathComponent("Applications", isDirectory: true) {
            return "~/Applications/" + url.lastPathComponent
        }
        #if INSTALLER_TEST
            if url.deletingLastPathComponent() == destination { return "/Applications/" + url.lastPathComponent }
        #endif
        return url.path
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let bar = NSMenu()
        let main = NSMenu()
        let section = bar.addItem(withTitle: tr("clips.installer"), action: nil, keyEquivalent: "")
        section.submenu = main
        main.addItem(
            withTitle: tr("close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(
            withTitle: tr("quit.clips.installer"),
            action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        NSApp.mainMenu = bar
        window = CompactWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = Design.heading
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.collectionBehavior = [.fullScreenNone]
        window.tabbingMode = .disallowed
        window.isMovableByWindowBackground = true
        window.backgroundColor = .white
        window.contentView = surface
        window.setContentSize(size)
        window.contentMinSize = size
        window.contentMaxSize = size
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        configure()
        window.center()
        #if INSTALLER_TEST
            if CommandLine.arguments.contains("--check") {
                window.alphaValue = 0
                window.ignoresMouseEvents = true
                window.orderBack(nil)
                startCheck()
                return
            }
        #endif
        window.makeKeyAndOrderFront(nil)
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
    }

    private func label(
        _ field: NSTextField, y: CGFloat, font: NSFont, ink: Int, x: CGFloat? = nil, right: CGFloat? = nil
    ) {
        field.font = font
        field.textColor = Design.color(ink)
        if Language.rtl, field === heading || field === hint { field.baseWritingDirection = .rightToLeft }
        field.alignment = .center
        field.isSelectable = false
        field.sizeToFit()
        let w = x == nil && right == nil ? size.width - 32 : ceil(field.frame.width) + 4
        let origin = right.map { Language.rtl ? $0 : size.width - w - $0 } ?? (x ?? size.width / 2) - w / 2
        field.frame = NSRect(
            x: round(origin), y: size.height - y - field.frame.height, width: w, height: field.frame.height)
        surface.addSubview(field)
    }
    private func configure() {
        let left = Language.rtl ? size.width - CGFloat(Design.iconX) : CGFloat(Design.iconX)
        let right = size.width - left
        let side = CGFloat(Design.iconSize)
        let base = size.height - CGFloat(Design.iconY) - side / 2
        label(heading, y: 33, font: .systemFont(ofSize: 23, weight: .semibold), ink: 0x102640)
        label(hint, y: 65, font: .systemFont(ofSize: 13), ink: 0x526479)
        label(credit, y: size.height - 34, font: .systemFont(ofSize: 12, weight: .medium), ink: 0x445C78, right: 18)
        source.frame = NSRect(x: left - side / 2, y: base, width: side, height: side)
        source.image = NSApp.applicationIconImage
        source.imageScaling = .scaleProportionallyUpOrDown
        source.setAccessibilityLabel("Clips")
        source.setAccessibilityHelp(Design.hint)
        surface.addSubview(source)
        target.frame = NSRect(x: right - side / 2, y: base, width: side, height: side)
        target.image = NSWorkspace.shared.icon(forFile: InstallPayload.applications.path)
        target.imagePosition = .imageOnly
        target.imageScaling = .scaleProportionallyUpOrDown
        target.title = ""
        target.isBordered = false
        target.bezelStyle = .regularSquare
        target.toolTip = tr("installer.install")
        target.target = self
        target.action = #selector(begin)
        target.keyEquivalent = "\r"
        target.wantsLayer = true
        target.layer?.cornerRadius = 16
        source.folder = target
        (window as? CompactWindow)?.tile = source
        target.setAccessibilityLabel(tr("install.clips.in.applications"))
        surface.addSubview(target)
        label(sourceTitle, y: 194, font: .systemFont(ofSize: 13, weight: .medium), ink: 0x202B38, x: left)
        label(targetTitle, y: 194, font: .systemFont(ofSize: 13, weight: .medium), ink: 0x202B38, x: right)
        spinner.frame = NSRect(
            x: size.width / 2 - 12, y: size.height - CGFloat(Design.iconY) - 12, width: 24, height: 24)
        spinner.style = .spinning
        spinner.isDisplayedWhenStopped = false
        surface.addSubview(spinner)
        launch.title = tr("open.clips")
        launch.action = #selector(openClips)
        reveal.title = Design.reveal
        reveal.action = #selector(showInFinder)
        for button in [reveal, launch] {
            button.target = self
            button.bezelStyle = .rounded
            button.controlSize = .large
            button.sizeToFit()
            button.isHidden = true
            surface.addSubview(button)
        }
        let x = round((size.width - reveal.frame.width - launch.frame.width - 6) / 2)
        let (first, second) = Language.rtl ? (launch, reveal) : (reveal, launch)
        first.setFrameOrigin(NSPoint(x: x, y: 85))
        second.setFrameOrigin(NSPoint(x: first.frame.maxX + 6, y: 85))
    }

    @objc func begin() { start(in: destination) }
    private func start(in directory: URL) {
        guard !busy, installed == nil else { return }
        busy = true
        window.standardWindowButton(.closeButton)?.isEnabled = false
        source.cancelDrag()
        target.isEnabled = false
        window.invalidateCursorRects(for: source)
        hint.stringValue = tr("copying.to.applications")
        surface.showArrow = false
        spinner.startAnimation(nil)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try InstallPayload.packaged().install(in: directory) }
            DispatchQueue.main.async { self.finished(result, directory: directory) }
        }
    }

    private func finished(_ result: Result<URL, Error>, directory: URL) {
        busy = false
        window.standardWindowButton(.closeButton)?.isEnabled = true
        spinner.stopAnimation(nil)
        switch result {
        case .success(let url):
            installed = url
            heading.stringValue = Design.success
            hint.baseWritingDirection = .leftToRight
            hint.stringValue = displayPath(url)
            hint.toolTip = hint.stringValue
            hint.lineBreakMode = .byTruncatingMiddle
            reveal.isHidden = false
            target.isHidden = true
            target.keyEquivalent = ""
            sourceTitle.isHidden = true
            targetTitle.isHidden = true
            source.frame = NSRect(x: size.width / 2 - 40, y: 126, width: 80, height: 80)
            source.setAccessibilityHelp(nil)
            source.alphaValue = 1
            launch.isHidden = false
            launch.keyEquivalent = "\r"
        case .failure(let issue):
            #if INSTALLER_TEST
                let cause = issue as NSError
                print("Installer result", checkStage, cause.domain, cause.code)
            #endif
            hint.stringValue = Design.hint
            target.isEnabled = true
            window.invalidateCursorRects(for: source)
            surface.showArrow = true
            showError(issue as? InstallIssue ?? .copy, directory: directory)
        }
    }

    private func showError(_ issue: InstallIssue, directory: URL) {
        let message = NSAlert()
        switch issue {
        case .damaged:
            message.messageText = tr("check.the.installer")
            message.informativeText = tr("the.installer.could.not.verify.the")
        case .occupied:
            message.messageText = tr("clips.is.already.installed")
            message.informativeText = tr("the.existing.copy.has.been.kept")
            message.addButton(withTitle: Design.reveal)
        case .permission:
            message.messageText = tr("can.t.write.to.applications")
            message.informativeText = tr("install.clips.for.your.account.only")
            if directory == destination {
                message.addButton(withTitle: tr("install.for.me"))
            } else {
                message.informativeText = tr("check.the.permissions.for.your.applications")
            }
        case .copy:
            message.messageText = tr("couldn.t.install.clips")
            message.informativeText = tr("check.the.available.storage.and.folder")
        }
        let dismiss = message.addButton(withTitle: tr("close"))
        dismiss.keyEquivalent = "\u{1B}"
        message.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            if issue == .occupied {
                NSWorkspace.shared.activateFileViewerSelecting([directory.appendingPathComponent("Clips.app")])
            } else if issue == .permission && directory == self.destination {
                let folder = self.home.appendingPathComponent(
                    "Applications", isDirectory: true)
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    self.start(in: folder)
                } catch { self.showError(.copy, directory: folder) }
            }
        }
    }

    @objc private func showInFinder() {
        guard let installed else { return }
        NSWorkspace.shared.activateFileViewerSelecting([installed])
    }

    @objc private func openClips() {
        #if INSTALLER_TEST
            NSApp.terminate(nil)
        #else
            guard let installed else { return }
            do { try InstallPayload.validate(installed) } catch {
                showError(.damaged, directory: installed.deletingLastPathComponent())
                return
            }
            NSWorkspace.shared.openApplication(at: installed, configuration: .init()) { _, error in
                DispatchQueue.main.async {
                    if error == nil {
                        NSApp.terminate(nil)
                    } else {
                        NSWorkspace.shared.activateFileViewerSelecting([installed])
                    }
                }
            }
        #endif
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        busy ? .terminateCancel : .terminateNow
    }
    func windowDidResignKey(_ notification: Notification) { source.cancelDrag() }
    func windowShouldClose(_ sender: NSWindow) -> Bool { !busy }
    #if INSTALLER_TEST
        func applicationWillTerminate(_ notification: Notification) {
            try? FileManager.default.removeItem(at: root)
        }
    #endif
}
