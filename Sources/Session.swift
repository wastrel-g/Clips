import AppKit
import Combine
import CryptoKit
import ServiceManagement

enum Pick: Equatable {
    case history(UUID)
    case snippet(UUID)
    case recognized(UUID)
    case address(UUID)
    case paths(UUID)
}
enum Scope: Equatable {
    case main, history, snippets
    case folder(UUID)
}

final class WorkQueue: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.wstrl.Clips.store", qos: .userInitiated)
    private let library: Library
    init(_ library: Library) { self.library = library }
    func perform<T: Sendable>(
        _ action: @escaping @Sendable (Library) throws -> T,
        completion: @escaping @MainActor @Sendable (Result<T, Error>) -> Void
    ) {
        queue.async { [self] in
            let result: Result<T, Error> = autoreleasepool { Result { try action(library) } }
            DispatchQueue.main.async { completion(result) }
        }
    }
    func finish(_ action: (Library) throws -> Void) throws { try queue.sync { try action(library) } }
}

@MainActor
final class Session: NSObject, ObservableObject {
    @Published var prefs: Preferences { didSet { if oldValue != prefs { preferencesChanged(oldValue) } } }
    private(set) var listVersion = 0
    @Published private(set) var history: [Clip] { didSet { listVersion &+= 1 } }
    @Published private(set) var folders: [Folder] {
        didSet {
            listVersion &+= 1
            reindexSnippets(previous: oldValue)
        }
    }
    private(set) var snippetIndex = [UUID: Data]()
    @Published var message: String?
    @Published private(set) var writeProblem: String?
    @Published private(set) var applyingPolicy = false
    @Published private(set) var policyFailed = false
    @Published private(set) var clearFailed = false
    @Published private(set) var recordingUnavailable = false
    @Published private(set) var capturePending = 0
    @Published private(set) var recoveringPreferences = false
    @Published private(set) var badRecords: Int
    let badFolders: Bool
    var readOnly: Bool { badRecords > 0 || badFolders || recoveringPreferences }
    var persistentProblem: String? {
        if readOnly { return Issue.recovery.errorDescription }
        if policyFailed {
            return tr("cleanup.and.limits.pending.retry.in")
        }
        if clearFailed { return tr("history.cleanup.failed") }
        if snippetError { return tr("snippet.changes.not.saved") }
        return writeProblem
    }
    var statusText: String? { message ?? persistentProblem }
    private var policyGeneration = 0
    private(set) var clearing = false
    private var retryClearIDs: Set<UUID>?
    private var retryWrite: (count: Int, epoch: UInt64, app: String?, attempt: Int)?
    @Published private(set) var canUndoDeletion = false
    @Published private(set) var pendingRemoval: UUID?
    private var undoClip: DeletedClip?
    private var undoVersion = 0
    var missingFile: ((UUID) -> Void)?
    @Published var installing = false
    @Published var xmlBusy = false
    private var saving = false
    private(set) var folderWrites = 0
    private var pauseTimer: Timer?
    private var finishing = false
    private var ocrGeneration = 0
    private var finishedCaptureActions = [() -> Void]()
    @Published var keyErrors = [String: String]()
    @Published var needsAccessibility = false
    @Published var denied = false
    @Published var loginEnabled = false
    @Published var protectedSession = false
    @Published var snippetError = false
    @Published private(set) var transferring = false
    @Published private(set) var transferMessage: String?
    @Published var checkingUpdate = false
    @Published var updateSummary: String?

    var refreshUI: (() -> Void)?
    var command: ((String) -> Void)?
    private(set) var hotKeys: HotKeys?
    let demo: Bool
    let updater: AppUpdater
    let store: WorkQueue
    let board: NSPasteboard
    var monitor: BoardMonitor
    private let defaults: UserDefaults?
    private let watcher = ScreenshotWatcher()
    private let recognition = DispatchQueue(label: "dev.wstrl.Clips.recognition", qos: .utility)
    private var recognitionIDs = [UUID: Data]()
    private var timer: Timer?
    private var housekeeping: Timer?
    var pollerActive: Bool { timer?.isValid == true }
    private var lastPause = false
    private var polling = false
    private var waitingBytes = 0
    private var captureEpoch: UInt64 = 0
    private var pasteEpoch: UInt64 = 0
    private var suspensionReasons = Set<String>()
    private var clearDeadline: Date?
    private var saveTask: DispatchWorkItem?
    private var folderVersion = 0
    private var savedVersion = 0
    private var muted = false
    @Published private(set) var pendingPaste = false
    @Published private(set) var pasteQueue: PasteQueue?
    private(set) var copyPanel: CopyPanel?
    var batchNotice: ((String?) -> Void)?
    var target: pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var activeApp: String? { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    var blocked: Bool { protectedSession || recordingPaused || denied || readOnly || finishing }
    var recordingPaused: Bool { lastPause || prefs.paused }
    var storageBytes: Int { history.reduce(0) { $0 + $1.footprint } }
    var pinnedCount: Int { history.count(where: \.isPinned) }
    var pinnedBytes: Int { history.reduce(0) { $0 + ($1.isPinned ? $1.footprint : 0) } }

    init(
        library: Library, board: NSPasteboard, defaults: UserDefaults?, demo: Bool = false, updater: AppUpdater? = nil,
        startingUpdate: Bool = false
    ) throws {
        self.demo = demo
        self.updater = updater ?? AppUpdater(defaults: demo ? nil : defaults)
        self.board = board
        self.defaults = defaults
        badRecords = library.unreadable
        badFolders = library.unreadableFolders
        var p = Preferences()
        var invalid = false
        if let original = defaults?.object(forKey: "preferences.v1") {
            if let data = original as? Data, let parsed = try? JSONDecoder().decode(Preferences.self, from: data),
                (1...2).contains(parsed.schema ?? 1)
            {
                p = parsed
                p.schema = 2
            } else {
                if !startingUpdate, defaults?.object(forKey: "preferences.damaged") == nil {
                    defaults?.set(original, forKey: "preferences.damaged")
                }
                invalid = true
                p.maxItems = 1000
                p.maxSize = 4096
                p.automatic = false
                p.pausedUntil = .distantFuture
            }
        }
        p.normalize()
        Language.current = p.language
        let recovery = invalid || library.recovering
        var failed = false
        if !recovery, p.clearEvery > 0 {
            let time =
                defaults?.object(forKey: "clearDeadline") as? Date ?? Date().addingTimeInterval(Double(p.clearEvery))
            // The previous binary may still have to resume. Defer all destructive work
            // until the replacement has reported a usable session.
            if !startingUpdate, time <= Date() {
                let ids = defaults?.stringArray(forKey: "clearRetryIDs")?.compactMap(UUID.init(uuidString:))
                let batch = ids.map { Set($0) } ?? library.unpinnedCaptures
                do {
                    try library.deleteCopies(batch)
                    defaults?.removeObject(forKey: "clearRetryIDs")
                    clearDeadline = Date().addingTimeInterval(Double(p.clearEvery))
                } catch {
                    retryClearIDs = batch
                    clearFailed = true
                    defaults?.set(batch.map(\.uuidString), forKey: "clearRetryIDs")
                    clearDeadline = time
                }
            } else {
                clearDeadline = time
            }
            if !startingUpdate { defaults?.set(clearDeadline, forKey: "clearDeadline") }
        }
        if !recovery && !startingUpdate {
            do {
                try library.apply(p)
                defaults?.removeObject(forKey: "retention.pending")
            } catch {
                failed = true
                defaults?.set(true, forKey: "retention.pending")
            }
        }
        library.sortOnly(p.sort)
        prefs = p
        policyFailed = failed
        recoveringPreferences = invalid
        lastPause = p.paused
        history = library.records.filter { !p.protect || !$0.hidden }
        folders = try library.takeInitialFolders()
        store = WorkQueue(library)
        monitor = BoardMonitor(board)
        super.init()
        reindexSnippets(previous: [])
        library.didEnterRecovery = { [weak self] records, count in
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.badRecords = count
                self.resetMonitor()
                self.refreshScreenshots()
                self.receive(records)
                self.refreshUI?()
                self.command?("general")
            }
        }
    }

    private func reindexSnippets(previous: [Folder]) {
        func includeShort(_ list: [Folder]) -> Bool {
            list.lazy.filter(\.enabled).flatMap(\.snippets)
                .filter { $0.enabled && !$0.text.isEmpty }.prefix(201).count > 200
        }
        let short = includeShort(folders)
        let samePolicy = short == includeShort(previous)
        // Unedited folders share their snippet arrays. Only revisit them when the size
        // threshold changes. Resolve removals last so a move can reuse its old index.
        var old = [UUID: String]()
        var changed = [Snippet]()
        for i in 0..<max(previous.count, folders.count) {
            let from = previous.indices.contains(i) ? previous[i] : nil
            let to = folders.indices.contains(i) ? folders[i] : nil
            if samePolicy && from?.enabled == to?.enabled && from?.snippets == to?.snippets { continue }
            if let from, from.enabled {
                for item in from.snippets where snippetIndex[item.id] != nil { old[item.id] = item.text }
            }
            if let to, to.enabled {
                for item in to.snippets
                where item.enabled && !item.text.isEmpty
                    && (short || item.text.utf8.count > Snippet.longTextBytes)
                {
                    changed.append(item)
                }
            }
        }
        changed.removeAll { old.removeValue(forKey: $0.id) == $0.text }
        for id in old.keys { snippetIndex.removeValue(forKey: id) }
        @Sendable func build(_ item: Snippet) -> (UUID, Data) {
            // An empty value caches the decision to use localized matching for this short
            // string so an unrelated keystroke in the editor won't rescan the entire library.
            let indexed = item.text.utf8.count > Snippet.longTextBytes || SearchWords.canPrefilter(item.text)
            return (item.id, indexed ? SearchWords.normalize(item.text) : Data())
        }
        if changed.count > 200 && changed.reduce(0, { $0 + $1.text.utf8.count }) > mebibyte / 4 {
            let indices = SearchWords.bulkIndex(changed, transform: build)
            snippetIndex.reserveCapacity(snippetIndex.count + indices.count)
            for (id, index) in indices { snippetIndex[id] = index }
        } else {
            for item in changed { snippetIndex[item.id] = build(item).1 }
        }
    }

    func updateReady() {
        guard !readOnly else { return }
        if let clearDeadline {
            defaults?.set(clearDeadline, forKey: "clearDeadline")
            if clearDeadline <= Date() { clear(scheduled: true) }
        }
        applyPolicy()
    }

    func start() {
        finishing = false
        guard !demo, housekeeping == nil else { return }
        let hub = HotKeys()
        hub.callback = { [weak self] key in self?.command?(key) }
        hotKeys = hub
        registerShortcuts()
        resetMonitor()
        watcher.handler = { [weak self] url, finish in self?.screenshot(url, completion: finish) }
        lastPause = prefs.paused
        updatePermissions()
        refreshScreenshots()
        applyAppearance()
        NotificationCenter.default.addObserver(
            self, selector: #selector(layoutChanged), name: NSTextInputContext.keyboardSelectionDidChangeNotification,
            object: nil)
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(
            self, selector: #selector(activated(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        for name in [
            NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.screensDidSleepNotification,
            NSWorkspace.willSleepNotification,
        ] {
            ws.addObserver(self, selector: #selector(suspend(_:)), name: name, object: nil)
        }
        for name in [
            NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.screensDidWakeNotification,
            NSWorkspace.didWakeNotification,
        ] {
            ws.addObserver(self, selector: #selector(resume(_:)), name: name, object: nil)
        }
        startTimers()
        refreshUI?()
    }

    @objc private func layoutChanged() {
        objectWillChange.send()
        refreshUI?()
    }
    func startTimers() {
        guard housekeeping == nil, !finishing else { return }
        scheduleResume()
        let maintenance = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.maintain() }
        }
        maintenance.tolerance = 0.4
        RunLoop.main.add(maintenance, forMode: .common)
        housekeeping = maintenance
        refreshPoller()
    }

    private func refreshPoller() {
        guard housekeeping != nil, !blocked else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        let poller = Timer(timeInterval: 0.075, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        poller.tolerance = 0.012
        RunLoop.main.add(poller, forMode: .common)
        timer = poller
    }

    func finish(forUpdate: Bool = false) throws {
        saveTask?.cancel()
        captureEpoch &+= 1
        pasteEpoch &+= 1
        let clear = prefs.clearOnQuit && !forUpdate && !readOnly
        let copy = folders
        let save = folderVersion != savedVersion
        try store.finish { library in
            if save { try library.saveFolders(copy) }
            if clear { try library.deleteCopies(library.unpinnedCaptures) }
        }
        copyPanel?.close()
        finishing = true
        cancelQueue()
        pauseTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
        if !forUpdate { updater.stop() }
        timer?.invalidate()
        housekeeping?.invalidate()
        timer = nil
        housekeeping = nil
        watcher.setEnabled(false)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        hotKeys?.invalidate()
        if demo && !forUpdate { board.releaseGlobally() }
    }

    func preferencesChanged(_ old: Preferences) {
        if muted { return }
        muted = true
        var p = prefs
        if p.maxItems != old.maxItems { p.maxItems = max(p.maxItems, pinnedCount) }
        if p.maxSize != old.maxSize { p.maxSize = max(p.maxSize, (pinnedBytes + mebibyte - 1) / mebibyte) }
        p.normalize()
        if p != prefs { prefs = p }
        muted = false
        if !recoveringPreferences, let data = try? JSONEncoder().encode(p) {
            defaults?.set(data, forKey: "preferences.v1")
        }
        Language.current = p.language
        if p.language != old.language {
            copyPanel?.refreshLanguage()
            if !keyErrors.isEmpty { registerShortcuts() }
        }
        if p != old { listVersion &+= 1 }
        if p.theme != old.theme { applyAppearance() }
        if old.sort != p.sort || old.maxItems != p.maxItems || old.maxSize != p.maxSize || old.protect != p.protect {
            applyPolicy()
        }
        if p.pausedUntil != old.pausedUntil || p.protect != old.protect || p.excluded != old.excluded
            || p.excludeRemote != old.excludeRemote
        {
            lastPause = p.paused
            resetMonitor()
            scheduleResume()
        } else if p.enabled != old.enabled || p.screenshots != old.screenshots
            || p.skipUnattributedScreenshots != old.skipUnattributedScreenshots
        {
            cancelQueue()
            copyPanel?.close()
            // Changes to allowed formats are not a new privacy boundary. Preserve an unread copy.
            captureEpoch &+= 1
            retryWrite = nil
            writeProblem = nil
        }
        if p.ocr != old.ocr || p.enabled != old.enabled {
            ocrGeneration += 1
            recognitionIDs.removeAll()
        }
        refreshScreenshots()
        if p.clearEvery != old.clearEvery && !readOnly {
            retryClearIDs = nil
            defaults?.removeObject(forKey: "clearRetryIDs")
            clearFailed = false
            scheduleClear()
        }
        if old.automatic != p.automatic { updatePermissions() }
        refreshUI?()
    }

    private func receive(_ records: [Clip]) {
        history = prefs.protect ? records.filter { !$0.hidden } : records
        if let pasteQueue, pasteQueue.snapshots.isEmpty,
            !Set(pasteQueue.order.dropFirst(pasteQueue.position)).isSubset(of: history.map(\.captureID))
        {
            cancelQueue()
            batchNotice?(tr("an.item.changed.queue.canceled"))
        }
        if let pendingRemoval, !history.contains(where: { $0.captureID == pendingRemoval }) {
            self.pendingRemoval = nil
            if message == removalMessage { message = nil }
        }
    }
    func applyPolicy() {
        if prefs.protect { history.removeAll(where: \.hidden) }
        guard !readOnly else { return }
        let settings = prefs
        policyGeneration += 1
        let version = policyGeneration
        applyingPolicy = true
        defaults?.set(true, forKey: "retention.pending")
        store.perform(
            { lib in
                try lib.apply(settings)
                return lib.records
            },
            completion: { [weak self] result in
                guard let self, version == policyGeneration else { return }
                applyingPolicy = false
                switch result {
                case .success(let records):
                    policyFailed = false
                    defaults?.removeObject(forKey: "retention.pending")
                    receive(records)
                case .failure: policyFailed = true
                }
                refreshUI?()
            })
    }

    /// The damaged profile stays available. Restored defaults never shorten history on their own.
    func restorePreferences() {
        guard recoveringPreferences else { return }
        var clean = Preferences()
        clean.maxItems = 1000
        clean.maxSize = 4096
        clean.pausedUntil = .distantFuture
        clean.automatic = false
        guard let data = try? JSONEncoder().encode(clean) else { return }
        defaults?.set(data, forKey: "preferences.v1")
        defaults?.removeObject(forKey: "clearDeadline")
        defaults?.removeObject(forKey: "clearRetryIDs")
        recoveringPreferences = false
        prefs = clean
        resetMonitor()
        refreshUI?()
    }

    func exportRecovered() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.prompt = tr("save.copy")
        guard picker.runModal() == .OK, let destination = picker.url else { return }
        let url = destination.appendingPathComponent("Clips-Recovered-\(UUID().uuidString).sqlite")
        store.perform(
            { try $0.exportReadable(to: url) },
            completion: { [weak self] result in
                if case .failure(let error) = result {
                    self?.report(error)
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            })
    }
    func applyAppearance() {
        switch prefs.theme {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    func updatePermissions() {
        guard !demo else { return }
        let accessibility = prefs.automatic && !AXIsProcessTrusted()
        if needsAccessibility != accessibility { needsAccessibility = accessibility }
        let login = SMAppService.mainApp.status == .enabled
        if loginEnabled != login { loginEnabled = login }
        if #available(macOS 15.4, *) {
            let isDenied = board.accessBehavior == .alwaysDeny
            if denied != isDenied {
                denied = isDenied
                resetMonitor()
                refreshScreenshots()
                refreshUI?()
            }
        }
    }
    func setLogin(_ enabled: Bool) {
        guard !demo else { return }
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            updatePermissions()
        } catch {
            notify(
                tr("move.clips.into.applications.and.retry"))
        }
    }
    var showsPasteSettings: Bool {
        guard prefs.automatic else { return false }
        if #available(macOS 27.3, *) { return true }
        return needsAccessibility
    }
    func clipboardSettings(open: (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        let root = "x-apple.systempreferences:com.apple.preference.security"
        if #available(macOS 15.4, *), let pane = URL(string: root + "?Privacy_Pasteboard"), open(pane) { return }
        if let page = URL(string: root) { _ = open(page) }
        notify(
            tr("find.paste.from.other.apps.in"))
    }
    func copyVersion(_ version: String) {
        do { try monitor.write(Payload(text: "Clips " + version), to: board, localOnly: true) } catch { report(error) }
    }
    private var pastePermissionPane: String {
        if #available(macOS 27.3, *) {
            return tr("system.app.protection.override")
        }
        if #available(macOS 27, *) {
            return tr("device.control.and.data.access")
        }
        return tr("accessibility")
    }
    func accessibilitySettings(open: (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        // A prompt alone may never appear, especially after an earlier request.
        let privacy = "x-apple.systempreferences:com.apple.preference.security"
        if let page = URL(string: privacy + "?Privacy_Accessibility"), open(page) { return }
        if let parent = URL(string: privacy) { _ = open(parent) }
        notify(
            tr("in.system.settings.open.privacy.security", pastePermissionPane))
    }
    func maintain() {
        if let time = clearDeadline, time <= Date(), !clearing, !clearFailed { clear(scheduled: true) }
        if lastPause && !prefs.paused { prefs.pausedUntil = nil }
        if !protectedSession && !readOnly { updater.tick() }
        if prefs.checkEvery > 0, prefs.updateDirectory != nil, !checkingUpdate,
            Date().timeIntervalSince(prefs.lastChecked ?? .distantPast) >= Double(prefs.checkEvery)
        {
            command?("checkUpdates")
        }
    }
    private func scheduleClear() {
        clearDeadline = prefs.clearEvery > 0 ? Date().addingTimeInterval(Double(prefs.clearEvery)) : nil
        defaults?.set(clearDeadline, forKey: "clearDeadline")
    }
    private func scheduleResume() {
        pauseTimer?.invalidate()
        guard let end = prefs.pausedUntil, end != .distantFuture else { return }
        let resume = Timer(fire: end, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.prefs.pausedUntil == end else { return }
                self.prefs.pausedUntil = nil
            }
        }
        pauseTimer = resume
        RunLoop.main.add(resume, forMode: .common)
    }
    func pause(seconds: TimeInterval?) {
        prefs.pausedUntil = seconds.map { Date().addingTimeInterval($0) } ?? .distantFuture
    }
    func togglePause() { prefs.pausedUntil = prefs.paused ? nil : .distantFuture }
    @objc private func activated(_ note: Notification) {
        updatePermissions()
        poll(force: true)
    }
    private func reason(_ notification: Notification) -> String {
        switch notification.name {
        case NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification:
            return "session"
        case NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification: return "screen"
        default: return "sleep"
        }
    }
    @objc func suspend(_ notification: Notification) {
        suspensionReasons.insert(reason(notification))
        pasteEpoch &+= 1
        protectedSession = true
        resetMonitor()
        refreshScreenshots()
        refreshUI?()
    }
    @objc func resume(_ notification: Notification) {
        suspensionReasons.remove(reason(notification))
        guard suspensionReasons.isEmpty else { return }
        protectedSession = false
        resetMonitor()
        refreshScreenshots()
        maintain()
        refreshUI?()
    }
    private func refreshScreenshots() {
        let enabled =
            !demo && !blocked && prefs.screenshots && prefs.enabled.contains(.image)
            && prefs.skipUnattributedScreenshots != true
        let started = watcher.setEnabled(enabled)
        if recordingUnavailable != !started { recordingUnavailable = !started }
    }
    func resetMonitor() {
        copyPanel?.close()
        captureEpoch &+= 1
        cancelQueue()
        forgetDeletion()
        retryWrite = nil
        writeProblem = nil
        monitor.reset(board, active: demo ? nil : activeApp)
        refreshPoller()
    }
    func poll(force: Bool = false) {
        guard !polling else { return }
        if lastPause && !prefs.paused {
            prefs.pausedUntil = nil
            return
        }
        if let retry = retryWrite {
            if retry.count != board.changeCount || retry.app != (demo ? nil : activeApp) || retry.epoch != captureEpoch
            {
                retryWrite = nil
                writeProblem = nil
            } else if force && retry.attempt < 3 {
                retryCapture()
                return
            }
        }
        guard !blocked, force || monitor.count != board.changeCount else { return }
        polling = true
        defer { polling = false }
        // A system pasteboard permission sheet can spin a nested run loop.
        // Leave the stored monitor free for pause, sleep and permission changes.
        let epoch = captureEpoch
        var sample = monitor
        defer { if captureEpoch == epoch { monitor = sample } }
        do {
            if let payload = try sample.sample(board, active: demo ? nil : activeApp, prefs: prefs, suspended: blocked),
                captureEpoch == epoch, !blocked
            {
                if pasteQueue?.collecting == true {
                    do { try pasteQueue?.append(payload, prefs: prefs) } catch { batchError(error) }
                    refreshUI?()
                }
                add(payload, boardVersion: sample.count)
            }
        } catch { if captureEpoch == epoch { report(error) } }
    }
    private func screenshot(_ url: URL, completion: @escaping @MainActor @Sendable (ScreenshotWatcher.Result) -> Void) {
        guard !blocked, prefs.screenshots, prefs.skipUnattributedScreenshots != true, prefs.enabled.contains(.image),
            !prefs.excludes(activeApp)
        else {
            completion(.skip)
            return
        }
        let limit = prefs.itemSize * mebibyte
        let epoch = captureEpoch
        Task { [weak self] in
            let body = await Task.detached(priority: .utility) { () -> Payload? in
                guard let stamp = FileStamp(url.path), let data = Media.localImage(url, limit: limit),
                    Media.scaled(data, pixels: 8) != nil, stamp == FileStamp(url.path)
                else { return nil }
                let type: BoardType
                switch url.pathExtension.lowercased() {
                case "png": type = .png
                case "jpg", "jpeg": type = .jpeg
                case "tif", "tiff": type = .tiff
                case "heic": type = BoardType("public.heic")
                case "heif": type = BoardType("public.heif")
                case "bmp": type = BoardType("com.microsoft.bmp")
                case "webp": type = BoardType("org.webmproject.webp")
                case "gif": type = BoardType("com.compuserve.gif")
                default: return nil
                }
                // Spotlight reports the file late and does not identify the original foreground application.
                return Payload([[Flavor(type.rawValue, data)]])
            }.value
            guard let self, epoch == self.captureEpoch, !self.blocked, self.prefs.screenshots,
                !self.prefs.excludes(self.activeApp)
            else {
                completion(.skip)
                return
            }
            guard let body else {
                completion(.retry)
                return
            }
            self.add(body) { saved in completion(saved ? .saved : .retry) }
        }
    }

    func afterCapture(_ action: @escaping () -> Void) {
        if capturePending == 0 { action() } else { finishedCaptureActions.append(action) }
    }
    private func captureFinished(_ bytes: Int) {
        waitingBytes -= bytes
        capturePending -= 1
        guard capturePending == 0 else { return }
        let actions = finishedCaptureActions
        finishedCaptureActions.removeAll()
        if !finishing && !protectedSession { for action in actions { action() } }
    }
    func retryCapture() {
        guard let retry = retryWrite else { return }
        retryWrite = nil
        guard !blocked, captureEpoch == retry.epoch, board.changeCount == retry.count,
            retry.app == (demo ? nil : activeApp)
        else {
            writeProblem = nil
            return
        }
        do {
            guard
                let payload = try BoardMonitor.read(
                    board, expected: retry.count, active: retry.app, previous: nil, prefs: prefs),
                captureEpoch == retry.epoch, !blocked
            else {
                writeProblem = nil
                return
            }
            add(payload, boardVersion: retry.count, attempt: retry.attempt + 1)
        } catch { report(error) }
    }
    func add(_ body: Payload, boardVersion: Int? = nil, attempt: Int = 0, completion: ((Bool) -> Void)? = nil) {
        let captured = prefs
        let epoch = captureEpoch
        let app = demo ? nil : activeApp
        guard !blocked, !captured.excludes(body.source) else {
            completion?(false)
            return
        }
        let bytes = body.byteCount
        guard waitingBytes + bytes <= max(32, captured.itemSize) * mebibyte else {
            report(Issue.tooBusy)
            completion?(false)
            return
        }
        let generation = ocrGeneration
        waitingBytes += bytes
        capturePending += 1
        store.perform(
            { lib -> ([Clip], UUID?, Data?) in
                let images = Media.images(body, prefs: captured)
                let revision = images.revision
                let thumb = captured.thumbnails ? images.entries.first.flatMap { Media.preview($0.data) } : nil
                let id = try lib.insert(
                    body, prefs: captured, thumbnail: thumb, revision: revision,
                    scannedImages: captured.ocr && body.items.count > 1 && !images.entries.isEmpty
                        ? images.entries.count : nil)
                return (lib.records, id, revision)
            },
            completion: { [weak self] result in
                guard let self else { return }
                defer { captureFinished(bytes) }
                switch result {
                case .success(let (records, id, revision)):
                    receive(records)
                    if boardVersion != nil { writeProblem = nil }
                    if let id, let revision, generation == ocrGeneration, prefs.ocr, prefs.enabled.contains(.image),
                        !blocked,
                        records.contains(where: { $0.id == id && $0.recognized == nil })
                    {
                        enqueueOCR(id, revision: revision)
                    }
                    completion?(true)
                case .failure(let error):
                    completion?(false)
                    guard let boardVersion, epoch == captureEpoch, !blocked, boardVersion == board.changeCount,
                        case Issue.storage = error
                    else {
                        report(error)
                        return
                    }
                    writeProblem = tr("copy.not.saved.retry.saving")
                    retryWrite = (boardVersion, epoch, app, attempt)
                    if attempt < 2 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6 * Double(attempt + 1)) { [weak self] in
                            guard let self, self.retryWrite?.count == boardVersion, self.retryWrite?.attempt == attempt
                            else { return }
                            self.retryCapture()
                        }
                    }
                    refreshUI?()
                }
            })
    }

    private func enqueueOCR(_ id: UUID, revision: Data) {
        guard recognitionIDs[id] != revision else { return }
        recognitionIDs[id] = revision
        let work = store
        let p = prefs
        let generation = ocrGeneration
        recognition.async { [weak self] in
            let text: String? = autoreleasepool {
                var body: Payload?
                try? work.finish { lib in
                    guard lib.records.contains(where: { $0.id == id && $0.imageRevision == revision }) else { return }
                    body = try lib.payload(id)
                }
                guard let body else { return nil }
                let images = Media.images(body, prefs: p)
                return images.revision == revision ? images.recognizeAll() : nil
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.ocrGeneration == generation, self.recognitionIDs[id] == revision else { return }
                self.recognitionIDs[id] = nil
                guard let text, self.prefs.ocr, self.prefs.enabled.contains(.image), !self.blocked,
                    self.history.contains(where: { $0.id == id && $0.imageRevision == revision })
                else { return }
                let current = self.prefs
                self.modify { try $0.recognize(id, text: text, prefs: current, revision: revision) }
            }
        }
    }
    func openCopy(_ clip: Clip, action: CopyAction, pid: pid_t?) {
        guard !blocked, !pendingPaste, clip.canGroup(prefs), copyPanel == nil else { return }
        let capture = clip.captureID
        let count = board.changeCount
        let epoch = captureEpoch
        let panel = CopyPanel(action)
        copyPanel = panel
        panel.dismissed = { [weak self] in self?.copyPanel = nil }
        panel.accept = { [weak self] text, copyOnly in
            guard let self, !blocked, epoch == captureEpoch,
                history.contains(where: { $0.captureID == capture && $0.canGroup(self.prefs) })
            else { throw Issue.missing }
            guard !pendingPaste else { throw Issue.busy }
            guard !text.isEmpty else { throw Issue.noText }
            guard text.utf8.count <= prefs.itemSize * mebibyte else { throw Issue.tooLarge }
            guard count == board.changeCount else { throw Issue.changed }
            if !copyOnly && !demo && pid != target { throw Issue.target }
            _ = try deliver(Payload(text: text), to: pid, count: count, copyOnly: copyOnly || !action.editing)
        }
        store.perform(
            { lib in
                guard lib.records.contains(where: { $0.captureID == capture }) else { throw Issue.missing }
                return try lib.payload(clip.id)
            },
            completion: { [weak self, weak panel] result in
                guard let self, let panel, copyPanel === panel, !blocked else { return }
                do { panel.show(try result.get(), prefs: prefs) } catch { panel.fail(error) }
            })
    }

    func copyImageText(_ id: UUID, index: Int) {
        guard !blocked, !pendingPaste, prefs.ocr, prefs.enabled.contains(.image),
            let row = history.first(where: { $0.id == id }), !row.hidden,
            row.imageItems?.contains(index) == true
        else {
            report(Issue.privacy)
            return
        }
        let settings = prefs
        let work = store
        let count = board.changeCount
        let version = row.captureID
        let generation = ocrGeneration
        let epoch = captureEpoch
        let selection = pasteEpoch
        pendingPaste = true
        recognition.async { [weak self] in
            let text: String? = autoreleasepool {
                var image: Payload?
                try? work.finish { library in
                    guard library.records.contains(where: { $0.captureID == version }) else { return }
                    let body = try library.payload(id)
                    guard body.items.indices.contains(index), !body.concealed else { return }
                    image = Payload([body.items[index]], remote: body.remote)
                }
                guard let image, let bytes = Media.image(image, prefs: settings) else { return nil }
                return Media.recognize(bytes)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pendingPaste = false
                guard !self.blocked, self.ocrGeneration == generation, self.captureEpoch == epoch,
                    self.pasteEpoch == selection,
                    self.history.contains(where: { $0.captureID == version })
                else { return }
                guard let text, !text.isEmpty else {
                    self.report(Issue.noText)
                    return
                }
                do {
                    try self.monitor.write(
                        Payload(text: text), to: self.board, expected: count, localOnly: self.prefs.localOnly == true)
                    self.message = nil
                    self.refreshUI?()
                } catch { self.report(error) }
            }
        }
    }

    func clearDerived() {
        ocrGeneration += 1
        recognitionIDs.removeAll()
        modify { try $0.clearDerived() }
    }
    func modify(_ mutation: @escaping @Sendable (Library) throws -> Void) {
        guard !readOnly, !finishing else { return }
        store.perform(
            { lib in
                try mutation(lib)
                return lib.records
            },
            completion: { [weak self] result in
                switch result {
                case .success(let clips): self?.receive(clips)
                case .failure(let error): self?.report(error)
                }
            })
    }
    private func forgetDeletion() {
        undoVersion += 1
        pendingRemoval = nil
        undoClip = nil
        canUndoDeletion = false
    }
    private var removalMessage: String {
        tr("after.pasting.confirm.deletion.in.the")
    }
    private func confirmPermanentRemoval() -> Bool {
        let alert = NSAlert()
        alert.messageText = tr("permanently.delete.this.item")
        alert.informativeText = tr("confidential.and.large.items.can.t")
        alert.addButton(withTitle: tr("action.cancel")).keyEquivalent = "\u{1B}"
        alert.addButton(withTitle: tr("delete")).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    func delete(_ id: UUID, expected: UUID? = nil) {
        guard !readOnly, !finishing else {
            report(Issue.recovery)
            return
        }
        guard let item = history.first(where: { $0.id == id }), expected == nil || item.captureID == expected else {
            report(Issue.changed)
            return
        }
        guard item.supportsUndo || confirmPermanentRemoval() else { return }
        guard !protectedSession, !finishing else { return }
        let captureID = item.captureID
        pasteEpoch &+= 1
        forgetDeletion()
        let version = undoVersion
        store.perform(
            { lib in
                let undo = try lib.removeForUndo(id, captureID: captureID)
                return (lib.records, undo)
            },
            completion: { [weak self] result in
                guard let self else { return }
                do {
                    let (records, undo) = try result.get()
                    receive(records)
                    guard version == undoVersion, let undo, !protectedSession else { return }
                    message = nil
                    undoClip = undo
                    canUndoDeletion = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                        if self?.undoVersion == version { self?.forgetDeletion() }
                    }
                } catch { report(error) }
            })
    }
    func undoDeletion() {
        guard let undoClip, !protectedSession else { return }
        let current = prefs
        forgetDeletion()
        modify { try $0.restore(undoClip, prefs: current) }
    }
    func confirmRemoval() {
        guard let stamp = pendingRemoval, let item = history.first(where: { $0.captureID == stamp }) else { return }
        message = nil
        delete(item.id, expected: stamp)
    }
    func setPinned(_ pinned: Bool, captureID: UUID) {
        guard !protectedSession, !readOnly, !finishing else { return }
        let settings = prefs
        modify { try $0.setPinned(pinned, captureID: captureID, prefs: settings) }
    }

    func clear(scheduled: Bool = false, includingPinned: Bool = false) {
        guard !readOnly, !clearing else { return }
        cancelQueue()
        forgetDeletion()
        copyPanel?.close()
        clearing = true
        pasteEpoch &+= 1
        if !scheduled {
            resetMonitor()
        } else {
            retryWrite = nil
            writeProblem = nil
        }
        let deadline = clearDeadline
        let retry = scheduled ? retryClearIDs : nil
        store.perform(
            { lib -> ([Clip], Set<UUID>?) in
                let ids =
                    retry ?? (includingPinned && !scheduled ? Set(lib.records.map(\.captureID)) : lib.unpinnedCaptures)
                do {
                    try lib.deleteCopies(ids, includingPinned: !scheduled && includingPinned)
                    return (lib.records, nil)
                } catch { return (lib.records, ids) }
            },
            completion: { [weak self] result in
                guard let self else { return }
                clearing = false
                if case .success(let (records, failed)) = result {
                    receive(records)
                    if deadline == clearDeadline {
                        retryClearIDs = failed
                        defaults?.set(failed?.map(\.uuidString), forKey: "clearRetryIDs")
                        clearFailed = failed != nil
                        if failed == nil, prefs.clearEvery > 0 { scheduleClear() }
                    }
                    refreshUI?()
                }
            })
    }

    func report(_ error: Error) {
        notify((error as? Issue)?.errorDescription ?? Issue.storage.errorDescription ?? "Clips")
    }
    func notify(_ text: String) {
        message = text
        refreshUI?()
    }
}

extension Session {
    func registerShortcuts() {
        keyErrors.removeAll()
        var owners = [KeyChord: String]()
        func register(_ id: String, _ name: String, _ key: KeyChord) {
            if let owner = owners[key] {
                keyErrors[id] = tr("shortcut.in.use.by", owner)
                return
            }
            owners[key] = name
            do { try hotKeys?.assign(id, key) } catch { keyErrors[id] = error.localizedDescription }
        }
        for (id, name) in KeyChord.actions {
            if let key = prefs.shortcuts[id] { register(id, name, key) }
        }
        for (id, name, key) in bindings(folders) { register(id, name, key) }
        if prefs.icon == .hidden && hotKeys?.isActive("settings") != true { prefs.icon = .normal }
    }

    private func bindings(_ list: [Folder]) -> [(String, String, KeyChord)] {
        var result = [(String, String, KeyChord)]()
        for folder in list where folder.enabled {
            if let key = folder.shortcut { result.append((folder.hotKeyID, folder.displayName, key)) }
            for item in folder.snippets where item.enabled {
                if let key = item.shortcut { result.append((item.hotKeyID, item.name, key)) }
            }
        }
        return result
    }

    private func snippetPosition(_ id: String) -> (Int, Int)? {
        guard id.hasPrefix("snippet."), let uuid = UUID(uuidString: String(id.dropFirst(8))) else { return nil }
        for i in folders.indices {
            if let j = folders[i].snippets.firstIndex(where: { $0.id == uuid }) { return (i, j) }
        }
        return nil
    }

    func shortcut(for id: String) -> KeyChord? {
        if let (i, j) = snippetPosition(id) { return folders[i].snippets[j].shortcut }
        return prefs.shortcuts[id] ?? folders.first(where: { $0.hotKeyID == id })?.shortcut
    }

    func shortcutOwner(_ key: KeyChord, except id: String) -> String? {
        if let action = KeyChord.actions.first(where: { $0.0 != id && prefs.shortcuts[$0.0] == key }) {
            return action.1
        }
        return bindings(folders).first { $0.0 != id && $0.2 == key }?.1
    }

    func setShortcut(_ id: String, chord: KeyChord?) throws {
        guard !readOnly, !finishing, !transferring else { throw Issue.recovery }
        if id == "settings", chord == nil { throw Issue.shortcut }
        if let chord {
            guard chord.validForRegistration else { throw Issue.shortcut }
            if shortcutOwner(chord, except: id) != nil { throw Issue.duplicate }
        }
        var next = folders
        if let (i, j) = snippetPosition(id) {
            if next[i].enabled && next[i].snippets[j].enabled { try hotKeys?.assign(id, chord) }
            next[i].snippets[j].shortcut = chord
            updateFolders(next)
        } else if let i = folders.firstIndex(where: { $0.hotKeyID == id }) {
            if next[i].enabled { try hotKeys?.assign(id, chord) }
            next[i].shortcut = chord
            updateFolders(next)
        } else {
            guard KeyChord.actions.contains(where: { $0.0 == id }) else { throw Issue.missing }
            try hotKeys?.assign(id, chord)
            prefs.shortcuts[id] = chord
        }
        keyErrors[id] = nil
    }

    func updateFolders(_ value: [Folder], delay: Bool = false) {
        guard !transferring, !finishing, !readOnly, folders != value else { return }
        let old = bindings(folders)
        let new = bindings(value)
        let active = Set(new.map { $0.0 })
        for (key, _, _) in old where !active.contains(key) {
            try? hotKeys?.assign(key, nil)
            keyErrors[key] = nil
        }
        folders = value
        let previous = Dictionary(old.map { ($0.0, $0.2) }, uniquingKeysWith: { a, _ in a })
        var owners = [KeyChord: String]()
        for (id, name) in KeyChord.actions {
            if let chord = prefs.shortcuts[id] { owners[chord] = name }
        }
        for (id, name, key) in new where previous[id] == key && keyErrors[id] == nil { owners[key] = name }
        for (id, name, key) in new where previous[id] != key || keyErrors[id] != nil {
            if let owner = owners[key] {
                keyErrors[id] = tr("shortcut.in.use.by", owner)
                continue
            }
            do {
                guard key.validForRegistration else { throw Issue.shortcut }
                try hotKeys?.assign(id, key)
                owners[key] = name
                keyErrors[id] = nil
            } catch { keyErrors[id] = error.localizedDescription }
        }
        folderVersion += 1
        saveTask?.cancel()
        if delay {
            let task = DispatchWorkItem { [weak self] in self?.saveFolders() }
            saveTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: task)
        } else {
            saveFolders()
        }
    }

    func saveFolders() {
        guard !transferring, !readOnly, !saving, !finishing, folderVersion != savedVersion else { return }
        saving = true
        folderWrites += 1
        let version = folderVersion
        let state = folders
        store.perform(
            { try $0.saveFolders(state) },
            completion: { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    savedVersion = version
                    snippetError = false
                case .failure(let error):
                    snippetError = true
                    report(error)
                }
                saving = false
                if folderVersion != version { saveFolders() }
            })
    }

    func snippet(_ id: UUID) -> Snippet? {
        for folder in folders where folder.enabled {
            if let item = folder.snippets.first(where: { $0.id == id && $0.enabled }) { return item }
        }
        return nil
    }
    func resolve(_ pick: Pick, keys: Set<KeyMod>, explicit: Verb? = nil, copyOnly: Bool = false) throws -> Verb? {
        guard !pendingPaste, !finishing else { throw Issue.busy }
        guard !protectedSession else { throw Issue.privacy }
        let mod = try prefs.action(keys)
        guard case .history(let id) = pick, !copyOnly || explicit == .plain else { return nil }
        guard let clip = history.first(where: { $0.id == id }) else { throw Issue.missing }
        let verb = explicit ?? mod
        if verb == .plain && !clip.supportsPlain { throw Issue.noText }
        if readOnly && (verb == .remove || verb == .pasteRemove) { throw Issue.recovery }
        return verb
    }

    func select(_ pick: Pick, keys: Set<KeyMod> = [], pid: pid_t?, copyOnly: Bool = false, explicitAction: Verb? = nil)
    {
        do {
            let verb = try resolve(pick, keys: keys, explicit: explicitAction, copyOnly: copyOnly)
            if case .history(let id) = pick, verb == .remove {
                delete(id)
                return
            }
            pendingRemoval = nil
            let selectedCopy: UUID?
            if case .history(let id) = pick {
                selectedCopy = history.first(where: { $0.id == id })?.captureID
            } else {
                selectedCopy = nil
            }
            let captured = prefs
            let count = board.changeCount
            let chosen: Snippet?
            var prepared: Template.Plan?
            var currentText: String?
            if case .snippet(let id) = pick {
                guard let item = snippet(id) else { throw Issue.missing }
                chosen = item
                if item.macros { prepared = try Template.Plan(item.text) }
                if prepared?.needsClipboard == true {
                    if let problem = prepared?.warning { throw Issue.xml(problem) }
                    guard !blocked,
                        let content = try BoardMonitor.read(
                            board, expected: count, active: demo ? nil : activeApp, previous: nil, prefs: captured),
                        !content.concealed, let text = content.text
                    else { throw Issue.privacy }
                    currentText = text
                }
            } else {
                chosen = nil
            }
            let epoch = pasteEpoch
            let capture = captureEpoch
            let plan = prepared
            let input = currentText
            pendingPaste = true
            store.perform(
                { lib -> (Payload, Int?, Bool) in
                    switch pick {
                    case .history(let id):
                        let body = try lib.payload(id)
                        if body.concealed && captured.protect { throw Issue.privacy }
                        if verb != .plain && !body.filesAvailable { throw Issue.unavailableFile }
                        return (try verb == .plain ? body.plain() : body, nil, false)
                    case .address(let id):
                        guard let record = lib.records.first(where: { $0.id == id }), !record.hidden,
                            let link = record.address
                        else { throw Issue.noText }
                        return (Payload(text: link), nil, false)
                    case .paths(let id):
                        let body = try lib.payload(id)
                        guard !body.concealed, !body.fileURLs.isEmpty else { throw Issue.privacy }
                        return (Payload(text: body.fileURLs.map(\.path).joined(separator: "\n")), nil, false)
                    case .recognized(let id):
                        guard let clip = lib.records.first(where: { $0.id == id }), !clip.hidden,
                            let text = clip.recognized, !text.isEmpty
                        else { throw Issue.noText }
                        return (Payload(text: text), nil, false)
                    case .snippet:
                        guard let item = chosen, !item.text.isEmpty else { throw Issue.noText }
                        if !item.macros { return (Payload(text: item.text), nil, false) }
                        guard let plan else { throw Issue.expression }
                        let snapshot = lib.records.filter { !captured.protect || !$0.hidden }
                        var engine = Template()
                        engine.clipboard = {
                            guard let input else { throw Issue.expression }
                            return input
                        }
                        engine.history = { i in
                            guard i > 0, i <= snapshot.count else { throw Issue.expression }
                            let record = snapshot[i - 1]
                            let id = record.id
                            guard !record.hidden,
                                record.size <= mebibyte * 2, !captured.excludes(record.source),
                                let text = try lib.payload(id).text
                            else { throw Issue.privacy }
                            return text
                        }
                        let value = try engine.render(plan)
                        return (Payload(text: value.text), value.cursor, value.derived)
                    }
                },
                completion: { [weak self] result in
                    guard let self else { return }
                    pendingPaste = false
                    do {
                        let (value, cursor, derived) = try result.get()
                        guard !finishing, !protectedSession, epoch == pasteEpoch else { throw Issue.changed }
                        if derived && capture != captureEpoch { throw Issue.privacy }
                        if let chosen, snippet(chosen.id) != chosen { throw Issue.changed }
                        if case .history(let id) = pick,
                            !history.contains(where: { $0.id == id && $0.captureID == selectedCopy })
                        {
                            throw Issue.missing
                        }
                        if value.concealed && prefs.protect { throw Issue.privacy }
                        let posted =
                            try deliver(value, to: pid, count: count, copyOnly: copyOnly, cursor: cursor) == .sent
                        if case .history(let id) = pick {
                            if verb == .pasteRemove {
                                if posted && pid == getpid() {
                                    delete(id, expected: selectedCopy)
                                } else if posted {
                                    pendingRemoval = selectedCopy
                                    notify(removalMessage)
                                } else {
                                    notify(
                                        tr("automatic.paste.unavailable.press.v.item"))
                                }
                            } else {
                                let now = prefs
                                modify { try $0.touch(id, prefs: now) }
                            }
                        }
                        if case .snippet = pick, prefs.rememberSnippets, !derived,
                            !prefs.excludes(demo ? nil : activeApp),
                            prefs.enabled.contains(.text)
                        {
                            add(value)
                        }
                    } catch Issue.unavailableFile {
                        report(Issue.unavailableFile)
                        if case .history(let id) = pick, !protectedSession, epoch == pasteEpoch { missingFile?(id) }
                    } catch { report(error) }
                })
        } catch { report(error) }
    }

    private enum Delivery { case sent, copied, failedToSend }

    private func deliver(
        _ value: Payload, to pid: pid_t?, count: Int, copyOnly: Bool, cursor: Int? = nil
    ) throws
        -> Delivery
    {
        let requested = !copyOnly && prefs.automatic && !demo
        if requested && pid != target { throw Issue.target }
        let automatic = requested && PasteTarget.canPaste(to: pid)
        try monitor.write(value, to: board, expected: count, localOnly: prefs.localOnly == true)
        message = nil
        refreshUI?()
        if automatic
            && PasteTarget.send(
                pid: pid ?? 0, cursor: cursor, length: cursor == nil ? 0 : (value.text?.utf16.count ?? 0),
                board: board, expected: monitor.count, expectedText: pid == getpid() ? value.text : nil)
        {
            return .sent
        }
        if requested {
            updatePermissions()
            guard board.changeCount == monitor.count else { throw Issue.changed }
            notify(Issue.permission.errorDescription ?? "⌘V")
        }
        return automatic ? .failedToSend : .copied
    }
}

extension Session {
    private func checkBatch(_ copies: [UUID]) throws {
        guard !finishing, !pendingPaste, !clearing else { throw Issue.busy }
        guard !protectedSession, !denied else { throw Issue.privacy }
        let wanted = Set(copies)
        guard !copies.isEmpty, copies.count == wanted.count else { throw Issue.noSelection }
        let current = history.filter { wanted.contains($0.captureID) }
        guard current.count == copies.count else { throw Issue.missing }
        guard current.allSatisfy({ $0.canGroup(prefs) }) else { throw Issue.privacy }
    }

    private func batchError(_ error: Error) {
        guard !protectedSession, !finishing else { return }
        report(error)
        batchNotice?(message)
    }

    private func readBatch(
        _ copies: [UUID], separator: JoinSeparator?, preview: Bool = false,
        completion: @escaping (Payload, Int) throws -> Void
    ) {
        do { try checkBatch(copies) } catch {
            batchError(error)
            return
        }
        let epoch = pasteEpoch
        let capture = captureEpoch
        let count = board.changeCount
        let settings = prefs
        pendingPaste = true
        store.perform(
            { try $0.batchPayload(copies, separator: separator, prefs: settings, preview: preview) },
            completion: { [weak self] result in
                guard let self else { return }
                pendingPaste = false
                guard !finishing, !protectedSession, epoch == pasteEpoch, capture == captureEpoch else { return }
                do {
                    let body = try result.get()
                    try checkBatch(copies)
                    if separator != nil && body.byteCount > prefs.itemSize * mebibyte { throw Issue.tooLarge }
                    try completion(body, count)
                } catch { batchError(error) }
            })
    }

    func previewBatch(_ copies: [UUID], separator: JoinSeparator, show: @escaping (String) -> Void) {
        readBatch(copies, separator: separator, preview: true) { body, _ in
            guard let text = body.text else { throw Issue.noText }
            show(text)
        }
    }

    func join(
        _ copies: [UUID], separator: JoinSeparator, pid: pid_t?, copyOnly: Bool,
        beforeWrite: @escaping () -> Bool = { true }
    ) {
        readBatch(copies, separator: separator) { [weak self] body, count in
            guard let self else { return }
            guard count == board.changeCount else { throw Issue.changed }
            guard beforeWrite() else { return }
            pendingRemoval = nil
            let result = try deliver(body, to: pid, count: count, copyOnly: copyOnly)
            if result != .sent && !copyOnly {
                batchNotice?(tr("text.copied.press.v"))
            }
        }
    }

    func startQueue(_ copies: [UUID], pid: pid_t?) {
        guard pasteQueue == nil else {
            batchError(Issue.busy)
            return
        }
        do { try checkBatch(copies) } catch {
            batchError(error)
            return
        }
        pasteQueue = PasteQueue(copies, destination: pid)
        nextPaste(pid: pid)
    }

    func beginCollection() {
        guard !blocked, !pendingPaste, pasteQueue == nil else { return }
        poll()
        guard !blocked else { return }
        var queue = PasteQueue([], destination: nil)
        queue.collecting = true
        pasteQueue = queue
        refreshUI?()
    }

    func finishCollection() {
        guard pasteQueue?.collecting == true else { return }
        poll()
        guard pasteQueue?.total ?? 0 > 0 else {
            cancelQueue()
            return
        }
        pasteQueue?.collecting = false
        refreshUI?()
    }

    func nextPaste(pid: pid_t?, confirmSwitch: Bool = false, step: QueueStep = .next) {
        guard var queue = pasteQueue, !queue.collecting, !pendingPaste, !protectedSession, !finishing else { return }
        guard !queue.changed(pid) || confirmSwitch else {
            batchError(Issue.queueTarget)
            return
        }
        let original = queue
        switch step {
        case .back:
            guard queue.position > 0 else { return }
            queue.position -= 1
        case .repeatCurrent: break
        case .skip:
            if queue.position + 1 == queue.total {
                cancelQueue()
                return
            }
            queue.position += 1
            queue.prepared = false
            pasteQueue = queue
            refreshUI?()
            return
        case .next:
            if queue.atEnd {
                cancelQueue()
                return
            }
            if queue.prepared { queue.position += 1 }
        }
        let capture = queue.order[queue.position]
        let send: (Payload, Int) throws -> Void = { [weak self] body, count in
            guard let self, pasteQueue == original else { return }
            guard demo || pid == target else { throw Issue.target }
            pendingRemoval = nil
            let result = try deliver(body, to: pid, count: count, copyOnly: false)
            guard pasteQueue == original else { return }
            if result == .failedToSend {
                batchNotice?(tr("paste.not.confirmed.retry.this.step"))
                return
            }
            queue.destination = pid
            queue.prepared = true
            // A successful write only prepares the clipboard. Keep even the last
            // step available for correction until the user finishes explicitly.
            pasteQueue = queue
            let step = queue.progress
            let feedback =
                result == .sent
                ? tr("sent", step)
                : tr("copied.press.v", step)
            let shortcut = keyErrors["nextPaste"] == nil ? prefs.shortcuts["nextPaste"]?.label : nil
            let next = shortcut ?? tr("in.clips")
            refreshUI?()
            batchNotice?(queue.atEnd ? feedback : feedback + tr("queue.next.hint", next))
        }
        if let body = queue.snapshots[capture] {
            guard !blocked, !body.concealed, !prefs.excludes(body.source), !(prefs.excludeRemote && body.remote)
            else {
                batchError(Issue.privacy)
                return
            }
            let count = board.changeCount
            let epoch = captureEpoch
            pendingPaste = true
            store.perform(
                { _ in
                    guard body.filesAvailable else { throw Issue.unavailableFile }
                    return body
                },
                completion: { [weak self] result in
                    guard let self else { return }
                    pendingPaste = false
                    guard !blocked, captureEpoch == epoch, pasteQueue == original else { return }
                    do { try send(result.get(), count) } catch { batchError(error) }
                })
        } else {
            readBatch([capture], separator: nil, completion: send)
        }
    }

    func cancelQueue() {
        guard pasteQueue != nil else { return }
        pasteQueue = nil
        if message == Issue.queueTarget.errorDescription { message = nil }
        batchNotice?(nil)
        refreshUI?()
    }
}

extension Session {
    func offerMissingFile(_ id: UUID) {
        guard let item = history.first(where: { $0.id == id }), !item.hidden, !protectedSession else { return }
        let alert = NSAlert()
        alert.messageText = Issue.unavailableFile.localizedDescription
        alert.informativeText = tr("the.item.is.still.in.history")
        alert.addButton(withTitle: tr("copy.path"))
        alert.addButton(withTitle: tr("choose.another.file"))
        alert.addButton(withTitle: tr("delete.from.history")).hasDestructiveAction = true
        alert.addButton(withTitle: tr("cancel")).keyEquivalent = "\u{1B}"
        NSApp.bringClipsForward()
        let response = alert.runModal()
        guard !protectedSession, history.contains(where: { $0.id == id }) else { return }
        switch response {
        case .alertFirstButtonReturn: select(.paths(id), pid: nil, copyOnly: true)
        case .alertSecondButtonReturn:
            let panel = NSOpenPanel()
            let expected = board.changeCount
            guard panel.runModal() == .OK, let url = panel.url, !protectedSession else { return }
            let value = Payload([[Flavor(BoardType.fileURL.rawValue, url.dataRepresentation)]])
            do {
                try monitor.write(value, to: board, expected: expected, localOnly: prefs.localOnly == true)
                message = nil
                if prefs.enabled.contains(.files) { add(value) }
            } catch { report(error) }
        case .alertThirdButtonReturn: delete(id)
        default: break
        }
    }
    func chooseClipyDatabase() {
        guard !demo, !transferring, !readOnly, !finishing, !xmlBusy else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = true
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.prompt = tr("choose")
        picker.message = tr("quit.clipy.and.choose.its.database")
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            picker.directoryURL = support.appendingPathComponent("com.clipy-app.Clipy", isDirectory: true)
        }
        guard picker.runModal() == .OK, let url = picker.url else { return }
        let choice = NSAlert()
        choice.messageText = tr("import.from.clipy")
        choice.informativeText = tr("disabled.snippets.stay.disabled.old.history")
        choice.addButton(withTitle: tr("snippets.only"))
        choice.addButton(withTitle: tr("include.history"))
        choice.addButton(withTitle: tr("cancel")).keyEquivalent = "\u{1B}"
        let result = choice.runModal()
        guard result == .alertFirstButtonReturn || result == .alertSecondButtonReturn else { return }
        migrate(from: url, includingHistory: result == .alertSecondButtonReturn)
    }

    func migrate(from file: URL, includingHistory: Bool) {
        guard !transferring, !readOnly, !finishing, !xmlBusy else { return }
        saveTask?.cancel()
        let settings = prefs
        let current = folders
        let version = folderVersion
        transferring = true
        transferMessage = nil
        store.perform(
            { lib -> (ClipyTransfer, [Clip]) in
                let transfer = try lib.importClipy(
                    from: file, includingHistory: includingHistory, existing: current, prefs: settings)
                return (transfer, lib.records)
            },
            completion: { [weak self] result in
                guard let self else { return }
                transferring = false
                switch result {
                case .success(let (transfer, records)):
                    receive(records)
                    folders = transfer.folders
                    folderVersion += 1
                    savedVersion = folderVersion
                    snippetError = false
                    var message = tr("folders.added", transfer.folderCount)
                    if includingHistory {
                        message += tr("history.items.added.skipped", transfer.historyCount, transfer.skipped)
                        if transfer.skipped != 0 {
                            message += tr("clips.checks.duplicates.limits.formats.and")
                        }
                    }
                    transferMessage = message
                case .failure(let error):
                    if version != savedVersion { saveFolders() }
                    transferMessage = (error as? Issue ?? .importFile).localizedDescription
                }
            })
    }
}
