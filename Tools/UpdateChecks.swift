import AppKit
import CryptoKit

// Compiled only into the integration test. Serve the two exact GitHub requests from the test fixture.
private final class FixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        do {
            guard let url = request.url, request.httpMethod == "GET",
                request.value(forHTTPHeaderField: "Cookie") == nil,
                request.value(forHTTPHeaderField: "Authorization") == nil,
                url == AppRelease.feed
                    || url.absoluteString
                        == "https://github.com/wastrel-g/Clips/releases/download/v\(UpdateChecks.next)/Clips.zip"
            else { throw UpdateError.invalid }
            let file = UpdateChecks.root.appendingPathComponent("release").appendingPathComponent(url.lastPathComponent)
            let data = try Data(contentsOf: file)
            guard
                let response = HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Length": String(data.count)])
            else { throw UpdateError.connection }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

enum UpdateChecks {
    static let root = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
    static let from110 = root.lastPathComponent.hasSuffix("110")
    static let from111 = root.lastPathComponent.hasSuffix("111")
    static let from112 = root.lastPathComponent.hasSuffix("112")
    static let from113 = root.lastPathComponent.hasSuffix("113")
    static let from114 = root.lastPathComponent.hasSuffix("114")
    static let modern = from110 || from111 || from112 || from113 || from114
    static let patch = from114 ? 4 : (from113 ? 3 : (from112 ? 2 : (from111 ? 1 : 0)))
    static let prior = modern ? "1.1.\(patch)" : "1.0.2"
    static let next = modern ? "1.1.\(patch + 1)" : "1.0.3"
    static let fault = [
        "crash", "database", "hang", "late", "rollback110", "rollback111", "rollback112", "rollback113", "rollback114",
    ].contains(
        root.lastPathComponent)
    static let automatic = !["manual", "manual111", "manual112", "manual113", "manual114", "interactive"].contains(
        root.lastPathComponent)
    static let interactive = root.lastPathComponent == "interactive"
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

    private static func storageKey() throws -> SymmetricKey {
        let path = root.appendingPathComponent("storage.pipe").path
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw Issue.read }
        let pipe = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? pipe.close() }
        var state = stat()
        guard fstat(fd, &state) == 0, (state.st_mode & S_IFMT) == S_IFIFO, state.st_uid == getuid()
        else { throw Issue.read }
        let bytes = try pipe.read(upToCount: 32) ?? Data()
        guard bytes.count == 32 else { throw Issue.read }
        return SymmetricKey(data: bytes)
    }

    @MainActor static func session() throws -> Session {
        guard Bundle.main.bundleIdentifier?.hasPrefix("dev.wstrl.Clips.updatecheck.") == true,
            [
                "automatic", "manual", "interactive", "legacy", "crash", "database", "hang", "late", "delayed", "later",
                "from110", "rollback110", "auto111", "manual111", "rollback111", "auto112", "manual112", "rollback112",
                "auto113", "manual113", "rollback113", "auto114", "manual114", "rollback114",
            ]
            .contains(root.lastPathComponent)
        else { throw UpdateError.location }
        let defaults = UserDefaults.standard
        #if UPDATED_FIXTURE
            switch root.lastPathComponent {
            case "crash": exit(42)
            case "database": throw Issue.read
            case "hang": Thread.sleep(forTimeInterval: 65)
            default: break
            }
        #endif
        let file = root.appendingPathComponent("test.sqlite")
        let vault = try Vault(url: file, key: storageKey())
        let library = try Library(vault)
        #if !UPDATED_FIXTURE
            guard version == prior else { throw UpdateError.invalid }
            defaults.set(automatic, forKey: "updates.automatic")
            try library.insert(Payload(text: "example"), prefs: Preferences())
            #if PREVIOUS_110 || PREVIOUS_111 || PREVIOUS_112 || PREVIOUS_113 || PREVIOUS_114
                var greeting = Snippet(name: "Greeting", text: "hello")
                greeting.shortcut = KeyChord(code: 16, flags: KeyChord.ctrl | KeyChord.opt)
                guard let first = library.records.first else { throw Issue.read }
                try library.setPinned(true, captureID: first.captureID, prefs: Preferences())
            #else
                let greeting = Snippet(name: "Greeting", text: "hello")
            #endif
            try library.saveFolders([Folder(name: "Saved", snippets: [greeting])])
        #endif
        let updater = AppUpdater(defaults: defaults) { url, limit in
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [FixtureProtocol.self]
            return try await ReleaseDownload.fetch(url, limit: limit, configuration: configuration)
        }
        #if ORIGINAL_FIXTURE
            let session = try Session(
                library: library, board: .withUniqueName(), defaults: defaults, demo: true, updater: updater)
        #else
            let supervised = UpdateRelaunch(arguments: CommandLine.arguments)?.supervised == true
            let session = try Session(
                library: library, board: .withUniqueName(), defaults: defaults, demo: true, updater: updater,
                startingUpdate: supervised)
        #endif
        #if !UPDATED_FIXTURE
            session.prefs.language = .ru
            session.prefs.maxItems = 41
            session.prefs.clearOnQuit = true
            if root.lastPathComponent == "late" {
                session.prefs.clearEvery = 300
                defaults.set(Date.distantPast, forKey: "clearDeadline")
            }
            if fault || from112 || from113 || from114 {
                try Data(contentsOf: file).write(to: root.appendingPathComponent("original.sqlite"))
            }
        #endif
        return session
    }

    @MainActor static func beforeAcknowledgement() throws {
        #if UPDATED_FIXTURE
            if from112 || from113 || from114 {
                guard
                    try Data(contentsOf: root.appendingPathComponent("test.sqlite"))
                        == Data(contentsOf: root.appendingPathComponent("original.sqlite"))
                else { throw Issue.read }
            }
            if ["late", "rollback110", "rollback111", "rollback112", "rollback113", "rollback114"].contains(
                root.lastPathComponent)
            {
                throw UpdateError.restart
            }
        #endif
    }

    @MainActor private static func diskIsIntact(_ session: Session) -> Bool {
        do {
            let file = root.appendingPathComponent("test.sqlite")
            guard try Data(contentsOf: file) == Data(contentsOf: root.appendingPathComponent("original.sqlite")),
                !session.blocked
            else { return false }
            let library = try Library(Vault(url: file, key: storageKey()))
            guard let first = library.records.first, try library.payload(first.id).text == "example",
                try library.folders().first?.snippets.first?.text == "hello"
            else { return false }
            return true
        } catch { return false }
    }

    @MainActor private static func finish(_ message: String) {
        try? Data(message.utf8).write(to: root.appendingPathComponent("result"), options: .atomic)
        if let identifier = Bundle.main.bundleIdentifier, identifier.hasPrefix("dev.wstrl.Clips.updatecheck.") {
            UserDefaults.standard.removePersistentDomain(forName: identifier)
        }
        NSApp.terminate(nil)
    }

    @MainActor static func start(_ session: Session, relaunched: UpdateRelaunch?, aboutWindow: NSWindow?) {
        let updater = session.updater
        session.startTimers()
        #if !UPDATED_FIXTURE && !ORIGINAL_FIXTURE
            if ["delayed", "later"].contains(root.lastPathComponent) {
                let check = updater.canRestart
                var count = 0
                updater.canRestart = { mode in
                    count += 1
                    if count == 2 || self.root.lastPathComponent == "later" { return false }
                    return check?(mode) == true
                }
            }
        #endif
        Task {
            #if UPDATED_FIXTURE
                guard let relaunched, relaunched.background == automatic, version == next,
                    updater.status == .installed(next), updater.automatic == automatic,
                    session.history.first?.title == "example", session.folders.first?.snippets.first?.text == "hello",
                    session.prefs.clearOnQuit, session.prefs.maxItems == 41,
                    (try? String(contentsOf: root.appendingPathComponent("previous"), encoding: .utf8))
                        == String(relaunched.previousPID),
                    relaunched.previousPID != getpid(), (aboutWindow?.isVisible == true) == !automatic
                else {
                    finish("FAIL relaunch or stored data")
                    return
                }
                if modern {
                    do {
                        try session.store.finish { _ in }
                        if from112 && session.prefs.itemSize != 16 { throw Issue.read }
                        if from113 && session.prefs.itemSize != 32 { throw Issue.read }
                        if from114 && session.prefs.itemSize != 64 { throw Issue.read }
                        let file = root.appendingPathComponent("test.sqlite")
                        let key = try storageKey()
                        let vault = try Vault(url: file, key: key)
                        let reopened = try Library(vault)
                        guard vault.schema == 2, try !vault.hasLegacyLayout(), !reopened.recovering,
                            reopened.records.first?.isPinned == true,
                            let snippet = session.folders.first?.snippets.first, snippet.shortcut?.code == 16,
                            try reopened.folders() == session.folders, try !vault.keys().contains("folders")
                        else { throw Issue.read }
                    } catch {
                        finish("FAIL reopened library")
                        return
                    }
                }
                if let aboutWindow {
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    if let frame = aboutWindow.contentView?.superview,
                        let image = frame.bitmapImageRepForCachingDisplay(in: frame.bounds)
                    {
                        frame.cacheDisplay(in: frame.bounds, to: image)
                        try? image.representation(using: .png, properties: [:])?.write(
                            to: root.appendingPathComponent("updated.png"))
                    }
                }
                if fault {
                    finish("FAIL expected a failed startup")
                    return
                }
                if root.lastPathComponent != "legacy" {
                    guard relaunched.supervised else {
                        finish("FAIL missing supervisor")
                        return
                    }
                    for _ in 0..<50 {
                        if getpgid(relaunched.previousPID) == -1 && errno == ESRCH { break }
                        try? await Task.sleep(nanoseconds: 100_000_000)
                    }
                    guard getpgid(relaunched.previousPID) == -1 && errno == ESRCH else {
                        finish("FAIL previous app still running")
                        return
                    }
                }
                updater.check()
            #else
                try? Data(String(getpid()).utf8).write(to: root.appendingPathComponent("previous"))
                guard relaunched == nil, updater.automatic == automatic else {
                    finish("FAIL initial state")
                    return
                }
                if interactive { session.command?("updateSettings") } else if !automatic { updater.check() }
            #endif
            for _ in 0..<(interactive ? 3000 : 350) {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if case .failed(let reason) = updater.status {
                    if fault, reason == .restart, (try? InstalledApp(at: Bundle.main.bundleURL).version) == prior,
                        session.history.first?.title == "example", session.folders.first?.name == "Saved",
                        diskIsIntact(session)
                    {
                        finish("PASS restored prior build after \(root.lastPathComponent) with original data\n")
                        return
                    }
                    finish("FAIL \(reason)")
                    return
                }
                #if UPDATED_FIXTURE
                    if case .current = updater.status {
                        finish(
                            "PASS \(root.lastPathComponent) \(prior) to \(next), new process, data retained, up to date\n"
                        )
                        return
                    }
                #else
                    #if !ORIGINAL_FIXTURE
                        if root.lastPathComponent == "later", case .ready = updater.status {
                            updater.later()
                            if case .available = updater.status {
                                finish("PASS defer staged update\n")
                            } else {
                                finish("FAIL could not defer")
                            }
                            return
                        }
                    #endif
                    if !interactive && !automatic, case .available = updater.status { updater.download() }
                #endif
            }
            finish("FAIL timeout \(updater.status)")
        }
    }
}
