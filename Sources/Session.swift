import AppKit
import Combine
import CryptoKit
import ServiceManagement

enum Pick: Equatable {
    case history(UUID)
    case snippet(UUID)
    case recognized(UUID)
}
enum Scope: Equatable {
    case main, history, snippets
    case folder(UUID)
}

final class WorkQueue: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.wstrl.Clips.store", qos: .userInitiated)
    private let library: Library
    init(_ library: Library) { self.library = library }
    func perform<T>(
        _ action: @escaping (Library) throws -> T, completion: @escaping @MainActor (Result<T, Error>) -> Void
    ) {
        queue.async { [library] in
            let result: Result<T, Error> = autoreleasepool { Result { try action(library) } }
            DispatchQueue.main.async { completion(result) }
        }
    }
    func finish(_ action: (Library) throws -> Void) throws { try queue.sync { try action(library) } }
}

@MainActor
final class Session: NSObject, ObservableObject {
    @Published var prefs: Preferences { didSet { if oldValue != prefs { preferencesChanged(oldValue) } } }
    @Published private(set) var history: [Clip]
    @Published private(set) var folders: [Folder] {
        didSet { reindexSnippets(previous: oldValue) }
    }
    private(set) var snippetIndex = [UUID: Data]()
    @Published var message: String?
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
    private var recognitionIDs = Set<UUID>()
    private var timer: Timer?
    private var housekeeping: Timer?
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
    var pendingPaste = false
    var target: pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var activeApp: String? { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
    var blocked: Bool { protectedSession || prefs.paused || denied }
    var storageBytes: Int { history.reduce(0) { $0 + $1.footprint } }

    init(
        library: Library, board: NSPasteboard, defaults: UserDefaults?, demo: Bool = false, updater: AppUpdater? = nil
    ) throws {
        self.demo = demo
        self.updater = updater ?? AppUpdater(defaults: demo ? nil : defaults)
        self.board = board
        self.defaults = defaults
        var p = Preferences()
        if let data = defaults?.data(forKey: "preferences.v1") {
            guard let stored = try? JSONDecoder().decode(Preferences.self, from: data) else { throw Issue.read }
            p = stored
        }
        p.normalize()
        Language.current = p.language
        if p.clearEvery > 0 {
            let time =
                defaults?.object(forKey: "clearDeadline") as? Date ?? Date().addingTimeInterval(Double(p.clearEvery))
            if time <= Date() {
                try library.clear()
                clearDeadline = Date().addingTimeInterval(Double(p.clearEvery))
            } else {
                clearDeadline = time
            }
            defaults?.set(clearDeadline, forKey: "clearDeadline")
        }
        try library.apply(p)
        prefs = p
        history = library.records
        folders = try library.folders()
        store = WorkQueue(library)
        monitor = BoardMonitor(board)
        super.init()
        reindexSnippets(previous: [])
    }

    private func reindexSnippets(previous: [Folder]) {
        let old = Dictionary(
            previous.flatMap(\.snippets).map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
        var updated = [UUID: Data]()
        for folder in folders where folder.enabled {
            for item in folder.snippets where item.enabled && item.text.utf8.count > 384 {
                if let index = snippetIndex[item.id], old[item.id] == item.text {
                    updated[item.id] = index
                } else {
                    updated[item.id] = SearchWords.normalize(item.text)
                }
            }
        }
        snippetIndex = updated
    }

    func start() {
        guard !demo, timer == nil else { return }
        let hub = HotKeys()
        hub.callback = { [weak self] key in self?.command?(key) }
        hotKeys = hub
        registerShortcuts()
        resetMonitor()
        watcher.handler = { [weak self] url in self?.screenshot(url) }
        lastPause = prefs.paused
        updatePermissions()
        refreshScreenshots()
        applyAppearance()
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

    func startTimers() {
        guard timer == nil else { return }
        let poller = Timer(timeInterval: 0.075, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        poller.tolerance = 0.012
        RunLoop.main.add(poller, forMode: .common)
        timer = poller
        let maintenance = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.maintain() }
        }
        maintenance.tolerance = 0.4
        RunLoop.main.add(maintenance, forMode: .common)
        housekeeping = maintenance
    }

    func finish(forUpdate: Bool = false) throws {
        saveTask?.cancel()
        captureEpoch &+= 1
        pasteEpoch &+= 1
        let clear = prefs.clearOnQuit && !forUpdate
        let copy = folders
        let save = folderVersion != savedVersion
        try store.finish { library in
            if save { try library.saveFolders(copy) }
            if clear { try library.clear() }
        }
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
        p.normalize()
        if p != prefs { prefs = p }
        muted = false
        if let data = try? JSONEncoder().encode(p) { defaults?.set(data, forKey: "preferences.v1") }
        Language.current = p.language
        if p.theme != old.theme { applyAppearance() }
        if old.sort != p.sort || old.maxItems != p.maxItems || old.maxSize != p.maxSize || old.protect != p.protect {
            modify { try $0.apply(p) }
        }
        if p.pausedUntil != old.pausedUntil || p.protect != old.protect || p.excluded != old.excluded
            || p.enabled != old.enabled || p.excludeRemote != old.excludeRemote || p.screenshots != old.screenshots
        {
            resetMonitor()
            lastPause = p.paused
            refreshScreenshots()
        }
        if p.clearEvery != old.clearEvery { scheduleClear() }
        if old.automatic != p.automatic { updatePermissions() }
        refreshUI?()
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
                localized(
                    "Для запуска при входе переместите Clips в «Программы» и повторите попытку",
                    "Move Clips into Applications and retry changing the login item"))
        }
    }
    var showsPasteSettings: Bool {
        guard prefs.automatic else { return false }
        if #available(macOS 27.3, *) { return true }
        return needsAccessibility
    }
    private var pastePermissionPane: String {
        if #available(macOS 27.3, *) {
            return localized("Обход защиты системы и приложений", "System & App Protection Override")
        }
        if #available(macOS 27, *) {
            return localized("Управление устройством и доступ к данным", "Device Control and Data Access")
        }
        return localized("Универсальный доступ", "Accessibility")
    }
    func accessibilitySettings(open: (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        // A prompt alone may never appear, especially after an earlier request.
        let privacy = "x-apple.systempreferences:com.apple.preference.security"
        if let page = URL(string: privacy + "?Privacy_Accessibility"), open(page) { return }
        if let parent = URL(string: privacy) { _ = open(parent) }
        notify(
            localized(
                "В системных настройках откройте «Конфиденциальность и безопасность», затем «\(pastePermissionPane)»",
                "In System Settings, open Privacy & Security and select \(pastePermissionPane)"))
    }
    private func maintain() {
        if let time = clearDeadline, time <= Date() { clear() }
        if lastPause && !prefs.paused { prefs.pausedUntil = nil }
        if !protectedSession { updater.tick() }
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
        watcher.setEnabled(!demo && !blocked && prefs.screenshots && prefs.enabled.contains(.image))
    }
    func resetMonitor() {
        captureEpoch &+= 1
        monitor.reset(board, active: demo ? nil : activeApp)
    }
    func poll(force: Bool = false) {
        guard !polling else { return }
        if lastPause && !prefs.paused {
            prefs.pausedUntil = nil
            return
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
                add(payload)
            }
        } catch { if captureEpoch == epoch { report(error) } }
    }
    private func screenshot(_ url: URL) {
        guard !blocked, prefs.screenshots, prefs.enabled.contains(.image), !prefs.excludes(activeApp) else { return }
        let limit = prefs.itemSize * mebibyte
        let source = activeApp
        let epoch = captureEpoch
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let data = Media.localImage(url, limit: limit) else { return }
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
            default: return
            }
            DispatchQueue.main.async {
                guard let self, self.captureEpoch == epoch, !self.blocked, self.prefs.screenshots,
                    self.prefs.enabled.contains(.image)
                else { return }
                self.add(Payload([[Flavor(type.rawValue, data)]], source: source))
            }
        }
    }

    func add(_ body: Payload) {
        let captured = prefs
        guard !blocked, !captured.excludes(body.source) else { return }
        let bytes = body.byteCount
        guard waitingBytes + bytes <= max(32, captured.itemSize) * mebibyte else {
            report(Issue.tooBusy)
            return
        }
        waitingBytes += bytes
        store.perform(
            { lib -> ([Clip], UUID?) in
                let image = Media.image(body, prefs: captured)
                let thumb = image.flatMap(Media.preview)
                let id = try lib.insert(body, prefs: captured, thumbnail: thumb)
                return (lib.records, image == nil ? nil : id)
            },
            completion: { [weak self] result in
                guard let self else { return }
                waitingBytes -= bytes
                switch result {
                case .success(let (records, id)):
                    history = records
                    if let id, prefs.ocr, prefs.enabled.contains(.image), !blocked,
                        records.contains(where: { $0.id == id && $0.recognized == nil })
                    {
                        enqueueOCR(id)
                    }
                case .failure(let error): report(error)
                }
            })
    }

    private func enqueueOCR(_ id: UUID) {
        guard recognitionIDs.insert(id).inserted else { return }
        let work = store
        let p = prefs
        recognition.async { [weak self] in
            let text: String? = autoreleasepool {
                var image: Data?
                try? work.finish { lib in image = Media.image(try lib.payload(id), prefs: p) }
                return image.flatMap(Media.recognize)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.recognitionIDs.remove(id)
                guard let text, self.prefs.ocr, self.prefs.enabled.contains(.image), !self.blocked,
                    self.history.contains(where: { $0.id == id })
                else { return }
                let current = self.prefs
                self.modify { try $0.recognize(id, text: text, prefs: current) }
            }
        }
    }
    func modify(_ mutation: @escaping (Library) throws -> Void) {
        store.perform(
            { lib in
                try mutation(lib)
                return lib.records
            },
            completion: { [weak self] result in
                switch result {
                case .success(let clips): self?.history = clips
                case .failure(let error): self?.report(error)
                }
            })
    }
    func delete(_ id: UUID) {
        pasteEpoch &+= 1
        modify { try $0.delete(id) }
    }
    func clear() {
        pasteEpoch &+= 1
        resetMonitor()
        let deadline = clearDeadline
        store.perform(
            { lib in
                try lib.clear()
                return lib.records
            },
            completion: { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let records):
                    history = records
                    if deadline == clearDeadline, prefs.clearEvery > 0 { scheduleClear() }
                case .failure(let error):
                    report(error)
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
        let list = KeyChord.actions.map(\.0) + folders.filter(\.enabled).map(\.hotKeyID)
        for action in list {
            let folder = folders.first { $0.hotKeyID == action }
            guard let chord = prefs.shortcuts[action] ?? folder?.shortcut else { continue }
            do {
                try hotKeys?.assign(action, chord)
                keyErrors[action] = nil
            } catch { keyErrors[action] = (error as? Issue)?.errorDescription }
        }
        if prefs.icon == .hidden && hotKeys?.isActive("settings") != true { prefs.icon = .normal }
    }

    func setShortcut(_ id: String, chord: KeyChord?) throws {
        if id == "settings", chord == nil { throw Issue.shortcut }
        if let chord,
            prefs.shortcuts.contains(where: { $0.key != id && $0.value == chord })
                || folders.contains(where: { $0.hotKeyID != id && $0.shortcut == chord })
        {
            throw Issue.duplicate
        }
        let active = folders.first { $0.hotKeyID == id }?.enabled ?? true
        if active { try hotKeys?.assign(id, chord) }
        keyErrors[id] = nil
        if let index = folders.firstIndex(where: { $0.hotKeyID == id }) {
            var next = folders
            next[index].shortcut = chord
            updateFolders(next)
        } else {
            prefs.shortcuts[id] = chord
        }
    }

    func updateFolders(_ value: [Folder], delay: Bool = false) {
        guard !transferring, folders != value else { return }
        let oldIDs = Set(folders.filter(\.enabled).map(\.hotKeyID))
        let newIDs = Set(value.filter(\.enabled).map(\.hotKeyID))
        for key in oldIDs.subtracting(newIDs) {
            try? hotKeys?.assign(key, nil)
            keyErrors[key] = nil
        }
        for folder in value where folder.enabled && folder.shortcut != nil && !oldIDs.contains(folder.hotKeyID) {
            do {
                try hotKeys?.assign(folder.hotKeyID, folder.shortcut)
                keyErrors[folder.hotKeyID] = nil
            } catch { keyErrors[folder.hotKeyID] = error.localizedDescription }
        }
        folders = value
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
        guard !transferring else { return }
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
            })
    }

    func importFolders(_ imported: [Folder]) {
        var merged = folders
        var assigned = Set(prefs.shortcuts.values).union(folders.compactMap(\.shortcut))
        for var folder in imported {
            if let chord = folder.shortcut, !assigned.insert(chord).inserted {
                folder.shortcut = nil
                notify(
                    localized(
                        "Повторяющиеся сочетания при импорте пропущены",
                        "Duplicate shortcuts were omitted during import")
                )
            }
            merged.append(folder)
        }
        updateFolders(merged)
        refreshUI?()
    }
    func snippet(_ id: UUID) -> Snippet? {
        for folder in folders where folder.enabled {
            if let item = folder.snippets.first(where: { $0.id == id && $0.enabled }) { return item }
        }
        return nil
    }
    func select(_ pick: Pick, keys: Set<KeyMod> = [], pid: pid_t?, copyOnly: Bool = false, explicitAction: Verb? = nil)
    {
        guard !pendingPaste, !protectedSession else { return }
        do {
            let verb: Verb?
            if case .history(let id) = pick, !copyOnly {
                verb = try explicitAction ?? prefs.action(keys)
                if verb == .remove {
                    delete(id)
                    return
                }
            } else {
                verb = nil
            }
            let captured = prefs
            let count = board.changeCount
            let chosen: Snippet?
            var currentText: String?
            if case .snippet(let id) = pick {
                guard let item = snippet(id) else { throw Issue.missing }
                chosen = item
                if item.macros
                    && item.text.range(of: #"\{\{\s*clipboard\s*(\||\})"#, options: .regularExpression) != nil
                {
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
            let indices = history.map(\.id)
            let input = currentText
            pendingPaste = true
            store.perform(
                { lib -> (Payload, Int?, Bool) in
                    switch pick {
                    case .history(let id):
                        let body = try lib.payload(id)
                        if body.concealed && captured.protect { throw Issue.privacy }
                        return (try verb == .plain ? body.plain() : body, nil, false)
                    case .recognized(let id):
                        guard let clip = lib.records.first(where: { $0.id == id }), !clip.hidden,
                            let text = clip.recognized, !text.isEmpty
                        else { throw Issue.noText }
                        return (Payload(text: text), nil, false)
                    case .snippet:
                        guard let item = chosen, !item.text.isEmpty else { throw Issue.noText }
                        if !item.macros { return (Payload(text: item.text), nil, false) }
                        var engine = Template()
                        engine.clipboard = {
                            guard let input else { throw Issue.expression }
                            return input
                        }
                        engine.history = { i in
                            guard i > 0, i <= indices.count else { throw Issue.expression }
                            let id = indices[i - 1]
                            guard let record = lib.records.first(where: { $0.id == id }), !record.hidden,
                                record.size <= mebibyte * 2, !captured.excludes(record.source),
                                let text = try lib.payload(id).text
                            else { throw Issue.privacy }
                            return text
                        }
                        let value = try engine.render(item.text)
                        return (Payload(text: value.text), value.cursor, value.derived)
                    }
                },
                completion: { [weak self] result in
                    guard let self else { return }
                    pendingPaste = false
                    do {
                        let (value, cursor, derived) = try result.get()
                        guard !protectedSession, epoch == pasteEpoch else { throw Issue.changed }
                        if derived && capture != captureEpoch { throw Issue.privacy }
                        if let chosen, snippet(chosen.id) != chosen { throw Issue.changed }
                        if case .history(let id) = pick, !history.contains(where: { $0.id == id }) {
                            throw Issue.missing
                        }
                        if value.concealed && prefs.protect { throw Issue.privacy }
                        let requested = !copyOnly && prefs.automatic && !demo
                        if requested && pid != target { throw Issue.target }
                        let automatic = requested && PasteTarget.canPaste(to: pid)
                        try monitor.write(value, to: board, expected: count)
                        let posted =
                            automatic
                            && PasteTarget.send(
                                pid: pid ?? 0, cursor: cursor,
                                length: cursor == nil ? 0 : (value.text?.utf16.count ?? 0),
                                board: board, expected: monitor.count)
                        if automatic && !posted {
                            updatePermissions()
                            guard board.changeCount == monitor.count else { throw Issue.changed }
                            notify(Issue.permission.errorDescription ?? "⌘V")
                        }
                        if case .history(let id) = pick {
                            if verb == .pasteRemove {
                                if posted {
                                    delete(id)
                                } else {
                                    notify(
                                        localized(
                                            "Запись скопирована и осталась в истории, поскольку автовставка недоступна",
                                            "Item copied and kept in history because automatic paste is unavailable"))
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
                    } catch { report(error) }
                })
        } catch { report(error) }
    }
}

extension Session {
    func chooseClipyDatabase() {
        guard !demo, !transferring else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = true
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.prompt = localized("Выбрать", "Choose")
        picker.message = localized(
            "Закройте Clipy и выберите файл базы\nClips откроет базу только для чтения",
            "Quit Clipy and choose its database file\nClips opens the database for reading only")
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            picker.directoryURL = support.appendingPathComponent("com.clipy-app.Clipy", isDirectory: true)
        }
        guard picker.runModal() == .OK, let url = picker.url else { return }
        let choice = NSAlert()
        choice.messageText = localized("Перенос из Clipy", "Import from Clipy")
        choice.informativeText = localized(
            "Отключённые шаблоны останутся выключенными\nВ истории могут быть пароли без защитной метки\nClips добавит только те записи, для которых есть место",
            "Disabled snippets stay disabled\nOld history may contain unmarked passwords\nOnly items that fit will be added to Clips"
        )
        choice.addButton(withTitle: localized("Только шаблоны", "Snippets only"))
        choice.addButton(withTitle: localized("С историей", "Include history"))
        choice.addButton(withTitle: localized("Отмена", "Cancel")).keyEquivalent = "\u{1B}"
        let result = choice.runModal()
        guard result == .alertFirstButtonReturn || result == .alertSecondButtonReturn else { return }
        migrate(from: url, includingHistory: result == .alertSecondButtonReturn)
    }

    func migrate(from file: URL, includingHistory: Bool) {
        guard !transferring else { return }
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
                    history = records
                    folders = transfer.folders
                    folderVersion += 1
                    savedVersion = folderVersion
                    snippetError = false
                    var message = localized(
                        "Папок добавлено  \(transfer.folderCount)", "Folders added  \(transfer.folderCount)")
                    if includingHistory {
                        message += localized(
                            "\nЗаписей добавлено  \(transfer.historyCount)\nПропущено  \(transfer.skipped)",
                            "\nHistory items added  \(transfer.historyCount)\nSkipped  \(transfer.skipped)")
                        if transfer.skipped != 0 {
                            message += localized(
                                "\nClips проверяет повторы, лимиты, форматы и метки приватности",
                                "\nClips checks duplicates, limits, formats and privacy markers")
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
