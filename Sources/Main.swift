import AppKit

@main
enum Clips {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let controller = AppController()
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    }
}

@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    private var session: Session?
    private var menus: Menus?
    private var settings: SettingsWindow?
    private var editor: EditorWindow?
    private var search: SearchPanel?
    private var quitting = false
    private var restarting = false
    private var awaitingHandover = false
    private let relaunch = UpdateRelaunch(arguments: CommandLine.arguments)
    private var menuLanguage: Language = .automatic
    private var notice: ActionNotice?
    private var batchFeedback: ActionNotice?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditMenu()
        #if PREVIEW
            let args = CommandLine.arguments
            if args.contains("--inspect") {
                do {
                    try Preview.inspect()
                    return
                } catch { exit(1) }
            }
            if let index = args.firstIndex(of: "--preview"), args.indices.contains(index + 1) {
                do {
                    try Preview.export(to: URL(fileURLWithPath: args[index + 1], isDirectory: true))
                    exit(0)
                } catch {
                    FileHandle.standardError.write(Data("Preview failed\n".utf8))
                    exit(1)
                }
            }
            return
        #else
            if let relaunch, relaunch.supervised {
                // Return control to Launch Services. The previous binary is still watching us.
                Task { [self] in
                    do {
                        try relaunch.validate()
                        load()
                    } catch {
                        quitting = true
                        NSApp.terminate(nil)
                    }
                }
                return
            }
            if let identifier = Bundle.main.bundleIdentifier,
                let first = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
                    .first(where: {
                        $0.processIdentifier != getpid() && !$0.isTerminated
                            && ($0.launchDate ?? .distantPast) <= (NSRunningApplication.current.launchDate ?? Date())
                    })
            {
                if let relaunch, relaunch.previousPID == first.processIdentifier {
                    // Finish launching so Launch Services can report success to the retiring copy.
                    Task {
                        for _ in 0..<300 {
                            // Launch Services can keep the old bundle's running record after its process exits.
                            if first.isTerminated || (getpgid(relaunch.previousPID) == -1 && errno == ESRCH) {
                                load()
                                return
                            }
                            try? await Task.sleep(nanoseconds: 100_000_000)
                        }
                        NSApp.terminate(nil)
                    }
                    return
                }
                first.activate(options: [])
                NSApp.terminate(nil)
                return
            }
            load()
        #endif
    }

    private func load() {
        do {
            #if UPDATE_CHECK
                let session = try UpdateChecks.session()
            #else
                let library = try Library(
                    Vault.local(), memoryOnly: UserDefaults.standard.bool(forKey: Session.volatileMode))
                let session = try Session(
                    library: library, board: .general, defaults: .standard, startingUpdate: relaunch?.supervised == true
                )
            #endif
            if relaunch?.supervised == true && (session.readOnly || session.policyFailed || session.clearFailed) {
                throw UpdateError.restart
            }
            self.session = session
            session.updater.canRestart = { [weak self, weak session] background in
                guard let self, let session else { return false }
                return !self.quitting && !self.restarting && !session.transferring && !session.pendingPaste
                    && !session.xmlBusy && session.copyPanel == nil && !session.readOnly && !session.installing
                    && !session.applyingPolicy
                    && !session.clearing && session.capturePending == 0 && !session.snippetError
                    && !session.policyFailed && !session.clearFailed
                    && session.writeProblem == nil && self.menus?.isTracking != true
                    && !session.protectedSession && self.search?.visible != true
                    && (!background || (session.pasteQueue == nil && self.editor?.window.isKeyWindow != true))
                    && self.editor?.window.attachedSheet == nil
                    && self.settings?.window.attachedSheet == nil && NSApp.modalWindow == nil
            }
            session.updater.install = { [weak self] staged, background in
                guard let self else { throw UpdateError.restart }
                try await self.install(staged, background: background)
            }
            if menuLanguage != session.prefs.language { installEditMenu() }
            menus = Menus(session)
            session.missingFile = { [weak session] id in session?.offerMissingFile(id) }
            session.command = { [weak self] action in self?.handle(action) }
            session.batchNotice = { [weak self] text in
                guard let self else { return }
                self.notice?.update(nil)
                self.batchFeedback?.update(nil)
                if let text {
                    if self.batchFeedback == nil { self.batchFeedback = ActionNotice() }
                    self.batchFeedback?.update(text)
                }
            }
            session.refreshUI = { [weak self] in
                guard let self else { return }
                self.menus?.update()
                self.settings?.refreshLanguage()
                if let session = self.session, session.prefs.icon == .hidden, !session.protectedSession,
                    self.search?.visible != true, self.settings?.window.isKeyWindow != true,
                    let text = session.statusText
                {
                    if self.notice == nil { self.notice = ActionNotice() }
                    self.notice?.update(text)
                } else {
                    self.notice?.update(nil)
                }
                if self.menuLanguage != Language.current {
                    self.installEditMenu()
                    self.editor?.window.title = tr("snippets")
                }
                if self.session?.protectedSession == true {
                    self.batchFeedback?.update(nil)
                    self.menus?.cancel()
                    self.search?.hide()
                    self.editor?.window.orderOut(nil)
                }
            }
            #if UPDATE_CHECK
                try UpdateChecks.beforeAcknowledgement()
            #endif
            awaitingHandover = relaunch?.supervised == true
            try relaunch?.acknowledge()
            if let relaunch, relaunch.supervised {
                Task { [self] in
                    do {
                        try await relaunch.waitForHandover()
                        awaitingHandover = false
                        session.updateReady()
                        start(session)
                    } catch {
                        quitting = true
                        NSApp.terminate(nil)
                    }
                }
            } else {
                start(session)
            }
        } catch {
            if relaunch?.supervised == true {
                quitting = true
                NSApp.terminate(nil)
                return
            }
            NSApp.bringClipsForward()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = tr("couldn.t.open.clips")
            alert.informativeText = (error as? Issue ?? .storage).localizedDescription
            alert.addButton(withTitle: tr("retry"))
            alert.addButton(withTitle: tr("quit"))
            if alert.runModal() == .alertFirstButtonReturn {
                DispatchQueue.main.async { self.load() }
            } else {
                NSApp.terminate(nil)
            }
        }
    }

    private func start(_ session: Session) {
        session.optimizeHistory()
        if let relaunch {
            session.updater.didRelaunch()
            if !relaunch.background { showSettings(.about) }
        }
        #if UPDATE_CHECK
            UpdateChecks.start(session, relaunched: relaunch, aboutWindow: settings?.window)
        #else
            session.start()
            if session.readOnly || !UserDefaults.standard.bool(forKey: "introduced") {
                UserDefaults.standard.set(true, forKey: "introduced")
                showSettings(.general)
            }
        #endif
    }

    private func install(_ staged: StagedUpdate, background: Bool) async throws {
        guard let session, !quitting, !restarting else { throw UpdateError.install }
        guard session.updater.canRestart?(background) == true else { throw UpdateError.notReady }
        restarting = true
        session.installing = true
        defer {
            restarting = false
            session.installing = false
        }
        do {
            try session.finish(forUpdate: true)
        } catch { throw UpdateError.save }
        do {
            try staged.replace()
            do {
                try await UpdateRelaunch.open(staged, background: background)
            } catch {
                try staged.restore()
                throw UpdateError.restart
            }
            staged.complete()
            quitting = true
            NSApp.terminate(nil)
        } catch {
            session.start()
            throw error
        }
    }
    private func installEditMenu() {
        menuLanguage = Language.current
        let bar = NSMenu()
        let main = NSMenu()
        bar.addItem(NSMenuItem())
        bar.items[0].submenu = main
        main.addItem(withTitle: tr("settings"), action: #selector(openSettings), keyEquivalent: ",")
            .target = self
        main.addItem(
            withTitle: tr("quit.clips"), action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q")
        let edit = NSMenu(title: tr("edit"))
        bar.addItem(NSMenuItem())
        bar.items[1].submenu = edit
        edit.addItem(withTitle: tr("undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: tr("redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: tr("cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(
            withTitle: tr("copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: tr("paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(
            withTitle: tr("select.all"), action: #selector(NSText.selectAll(_:)),
            keyEquivalent: "a")
        let window = NSMenu(title: tr("window"))
        bar.addItem(NSMenuItem())
        bar.items[2].submenu = window
        window.addItem(
            withTitle: tr("close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(
            withTitle: tr("minimize"), action: #selector(NSWindow.performMiniaturize(_:)),
            keyEquivalent: "m"
        )
        NSApp.windowsMenu = window
        NSApp.mainMenu = bar
    }
    @objc private func openSettings() { showSettings() }
    private func showSettings(_ pane: SettingsPane? = nil) {
        guard let session, !restarting else { return }
        if settings == nil { settings = SettingsWindow(session) }
        settings?.show(pane)
    }
    private func show(_ scope: Scope, key: String) {
        guard let session, !session.protectedSession else { return }
        session.copyPanel?.abort()
        notice?.update(nil)
        batchFeedback?.update(nil)
        session.updatePermissions()
        session.poll()
        let chord = session.prefs.shortcuts[key] ?? session.folders.first(where: { $0.hotKeyID == key })?.shortcut
        if session.prefs.useSearch || key == "search" || key == "selectMany" {
            if search == nil { search = SearchPanel(session) }
            search?.open(scope, shortcut: chord, selecting: key == "selectMany")
        } else {
            search?.hide()
            menus?.show(scope, shortcut: chord)
        }
    }
    private func handle(_ action: String) {
        guard let session, !session.protectedSession, !restarting, !awaitingHandover else { return }
        if action == "cycle" {
            guard menus?.isTracking != true, NSApp.modalWindow == nil, let chord = session.prefs.shortcuts[action]
            else { return }
            if search == nil { search = SearchPanel(session) }
            search?.cyclePress(chord)
            return
        }
        if action == "nextPaste" && session.pasteQueue == nil { return }
        if !["main", "search", "history", "snippets"].contains(action) && !action.hasPrefix("folder.") {
            search?.hide()
        }
        switch action {
        case "settings": showSettings()
        case "updateSettings": showSettings(.about)
        case "keySettings": showSettings(.shortcuts)
        case "edit":
            if editor == nil { editor = EditorWindow(session) }
            editor?.show()
        case "main", "search": show(.main, key: action)
        case "history": show(.history, key: action)
        case "selectMany": show(.history, key: action)
        case "nextPaste":
            let pid = session.target
            session.updatePermissions()
            session.poll()
            session.nextPaste(pid: pid)
        case "collect": session.beginCollection()
        case "finishCollection": session.finishCollection()
        case "cancelQueue": session.cancelQueue()
        case "snippets": show(.snippets, key: action)
        case "pause": session.togglePause()
        case "5m": session.pause(seconds: 300)
        case "15m": session.pause(seconds: 900)
        case "1h": session.pause(seconds: 3600)
        case "clear": clearHistory()
        case "undoDeletion": session.undoDeletion()
        case "confirmRemoval": session.confirmRemoval()
        case "retryCapture": session.retryCapture()
        case "formats": showSettings(.types)
        case "general": showSettings(.general)
        case "historySettings": showSettings(.history)
        case "updateFolder": session.chooseUpdateFolder()
        case "manualUpdate", "checkUpdates": session.checkUpdates(manual: action == "manualUpdate")
        case "dismiss":
            session.message = nil
            if session.needsAccessibility || session.denied { showSettings(.general) }
            session.refreshUI?()
        case "quit": NSApp.terminate(nil)
        default:
            if action.hasPrefix("snippet."), let id = UUID(uuidString: String(action.dropFirst(8))),
                session.snippet(id) != nil
            {
                let origin = session.target
                session.updatePermissions()
                session.poll()
                session.select(.snippet(id), pid: origin)
                return
            }
            if action.hasPrefix("editSnippet."), let id = UUID(uuidString: String(action.dropFirst(12))),
                let folder = session.folders.first(where: { $0.snippets.contains(where: { $0.id == id }) })
            {
                if editor == nil { editor = EditorWindow(session) }
                editor?.state.select(folder.id)
                editor?.state.query = ""
                editor?.state.itemID = id
                editor?.show()
                return
            }
            if action.hasPrefix("edit."), let id = UUID(uuidString: String(action.dropFirst(5))) {
                if editor == nil { editor = EditorWindow(session) }
                editor?.state.select(id)
                editor?.state.query = ""
                editor?.state.itemID = nil
                editor?.show()
                return
            }
            if let folder = session.folders.first(where: { $0.hotKeyID == action }),
                FolderTree(session.folders).active.contains(folder.id)
            {
                show(.folder(folder.id), key: action)
            }
        }
    }
    private func clearHistory() {
        guard let session, !session.history.isEmpty else { return }
        let pins = session.pinnedCount
        if pins > 0 {
            let dialog = NSAlert()
            dialog.messageText = tr("clear.history")
            dialog.informativeText = tr("clear.confirm.pins", pins)
            dialog.addButton(withTitle: tr("cancel")).keyEquivalent = "\u{1B}"
            let others = dialog.addButton(withTitle: tr("clear.unpinned.items"))
            others.isEnabled = pins < session.history.count
            dialog.addButton(
                withTitle: tr("clear.all.including.pinned.items")
            )
            .hasDestructiveAction = true
            NSApp.bringClipsForward()
            let result = dialog.runModal()
            guard !session.protectedSession else { return }
            if result == .alertSecondButtonReturn { session.clear() }
            if result == .alertThirdButtonReturn { session.clear(includingPinned: true) }
            return
        }
        if session.prefs.confirmClear {
            let dialog = NSAlert()
            dialog.messageText = tr("clear.clipboard.history")
            dialog.informativeText = tr("snippets.and.the.clipboard.will.be")
            dialog.addButton(withTitle: tr("clear")).hasDestructiveAction = true
            dialog.addButton(withTitle: tr("cancel")).keyEquivalent = "\u{1B}"
            dialog.showsSuppressionButton = true
            NSApp.bringClipsForward()
            guard dialog.runModal() == .alertFirstButtonReturn else { return }
            if dialog.suppressionButton?.state == .on { session.prefs.confirmClear = false }
        }
        session.clear()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings(.general)
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitting, !awaitingHandover else { return .terminateNow }
        if restarting { return .terminateCancel }
        if session?.transferring == true || session?.xmlBusy == true {
            showSettings(.general)
            return .terminateCancel
        }
        do {
            try session?.finish()
            quitting = true
            return .terminateNow
        } catch {
            let alert = NSAlert()
            alert.messageText = tr("changes.weren.t.saved")
            alert.informativeText = tr("quitting.now.may.discard.recent.changes")
            alert.addButton(withTitle: tr("stay"))
            alert.addButton(withTitle: tr("quit")).hasDestructiveAction = true
            return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
        }
    }
}
