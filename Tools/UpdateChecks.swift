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
                    || url.absoluteString == "https://github.com/wastrel-g/Clips/releases/download/v1.0.2/Clips.zip"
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
    static let automatic = root.lastPathComponent == "automatic"
    static let interactive = root.lastPathComponent == "interactive"
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

    @MainActor static func session() throws -> Session {
        guard Bundle.main.bundleIdentifier?.hasPrefix("dev.wstrl.Clips.updatecheck.") == true,
            ["automatic", "manual", "interactive"].contains(root.lastPathComponent)
        else { throw UpdateError.location }
        let defaults = UserDefaults.standard
        let file = root.appendingPathComponent("test.sqlite")
        let vault = try Vault(url: file, key: SymmetricKey(data: Data(repeating: 3, count: 32)))
        let library = try Library(vault)
        #if !UPDATED_FIXTURE
            guard version == "1.0.1" else { throw UpdateError.invalid }
            defaults.set(automatic, forKey: "updates.automatic")
            try library.insert(Payload(text: "example"), prefs: Preferences())
            try library.saveFolders([Folder(name: "Saved")])
        #endif
        let updater = AppUpdater(defaults: defaults) { url, limit in
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [FixtureProtocol.self]
            return try await ReleaseDownload.fetch(url, limit: limit, configuration: configuration)
        }
        let session = try Session(
            library: library, board: .withUniqueName(), defaults: defaults, demo: true, updater: updater)
        #if !UPDATED_FIXTURE
            session.prefs.language = .ru
            session.prefs.maxItems = 41
            session.prefs.clearOnQuit = true
        #endif
        return session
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
        Task {
            #if UPDATED_FIXTURE
                guard let relaunched, relaunched.background == automatic, version == "1.0.2",
                    updater.status == .installed("1.0.2"), updater.automatic == automatic,
                    session.history.first?.title == "example", session.folders.first?.name == "Saved",
                    session.prefs.clearOnQuit, session.prefs.maxItems == 41,
                    (try? String(contentsOf: root.appendingPathComponent("previous"), encoding: .utf8))
                        == String(relaunched.previousPID),
                    relaunched.previousPID != getpid(), (aboutWindow?.isVisible == true) == !automatic
                else {
                    finish("FAIL relaunch or stored data")
                    return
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
                    finish("FAIL \(reason)")
                    return
                }
                #if UPDATED_FIXTURE
                    if case .current = updater.status {
                        finish(
                            "PASS \(root.lastPathComponent) 1.0.1 to 1.0.2, new process, data retained, up to date\n")
                        return
                    }
                #else
                    if !interactive && !automatic, case .available = updater.status { updater.download() }
                #endif
            }
            finish("FAIL timeout \(updater.status)")
        }
    }
}
