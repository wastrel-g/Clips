import AppKit
import Security

struct InstalledApp: Equatable, Sendable {
    let url: URL
    let identifier: String
    let version: String
    let build: Int
    let key: Data

    init(at url: URL) throws {
        let properties = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard properties.isSymbolicLink == false, properties.isDirectory == true else { throw UpdateError.location }
        let info = try Data(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        guard let values = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
            values["CFBundleExecutable"] as? String == "Clips",
            values["CFBundlePackageType"] as? String == "APPL",
            let identifier = values["CFBundleIdentifier"] as? String,
            let version = values["CFBundleShortVersionString"] as? String,
            let buildString = values["CFBundleVersion"] as? String, let build = Int(buildString), build > 0,
            let pinned = values["ClipsUpdatePublicKey"] as? String,
            let key = Data(base64Encoded: pinned), key.count == 32
        else { throw UpdateError.invalid }
        #if arch(arm64)
            let architecture = "arm64"
        #else
            let architecture = "x86_64"
        #endif
        let platforms = values["LSMinimumSystemVersionByArchitecture"] as? [String: String]
        if let minimum = platforms?[architecture] ?? values["LSMinimumSystemVersion"] as? String {
            let os = ProcessInfo.processInfo.operatingSystemVersion
            let system = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
            guard system.compare(minimum, options: .numeric) != .orderedAscending else { throw UpdateError.unsupported }
        }
        self.url = url
        self.identifier = identifier
        self.version = version
        self.build = build
        self.key = key
    }

    func verifySignature() throws {
        let flags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures | kSecCSStrictValidate))
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
            SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess
        else { throw UpdateError.invalid }
    }
}

// Staging and the running bundle share a volume. The previous app stays available until relaunch succeeds.
final class StagedUpdate {
    let current: InstalledApp
    let release: AppRelease
    private let folder: URL
    private let candidate: URL
    private var swapped = false

    init(archive: Data, current: InstalledApp, release: AppRelease) throws {
        try release.verify(archive)
        guard release.identifier == current.identifier, release.build > current.build,
            current.url.lastPathComponent == "Clips.app",
            !current.url.pathComponents.contains("AppTranslocation"),
            try current.url.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly != true
        else { throw UpdateError.location }
        let fs = FileManager.default
        let parent = current.url.deletingLastPathComponent()
        let folder = parent.appendingPathComponent(".Clips-" + UUID().uuidString, isDirectory: true)
        do {
            try fs.createDirectory(
                at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch { throw UpdateError.location }
        let candidate = folder.appendingPathComponent("Clips.app", isDirectory: true)
        do {
            let file = folder.appendingPathComponent("Clips.zip")
            try archive.write(to: file, options: .withoutOverwriting)
            let unpack = Process()
            unpack.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            unpack.arguments = ["-x", "-k", file.path, folder.path]
            unpack.standardInput = FileHandle.nullDevice
            unpack.standardOutput = FileHandle.nullDevice
            unpack.standardError = FileHandle.nullDevice
            try unpack.run()
            unpack.waitUntilExit()
            guard unpack.terminationStatus == 0 else { throw UpdateError.invalid }
            try Self.validate(candidate, release: release, key: current.key)
        } catch {
            try? fs.removeItem(at: folder)
            throw error
        }
        self.current = current
        self.release = release
        self.folder = folder
        self.candidate = candidate
    }

    private static func validate(_ url: URL, release: AppRelease, key: Data) throws {
        let update = try InstalledApp(at: url)
        guard update.identifier == release.identifier, update.build == release.build,
            update.version == release.version, update.key == key
        else { throw UpdateError.invalid }
        try update.verifySignature()
    }

    func replace() throws {
        guard !swapped, try InstalledApp(at: current.url) == current else { throw UpdateError.location }
        try current.verifySignature()
        try Self.validate(candidate, release: release, key: current.key)
        guard renamex_np(candidate.path, current.url.path, UInt32(RENAME_SWAP)) == 0 else {
            throw UpdateError.install
        }
        swapped = true
    }

    func restore() throws {
        guard swapped, renamex_np(candidate.path, current.url.path, UInt32(RENAME_SWAP)) == 0 else {
            throw UpdateError.restart
        }
        swapped = false
    }

    func complete() {
        guard swapped else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    deinit {
        if !swapped { try? FileManager.default.removeItem(at: folder) }
    }
}

struct UpdateRelaunch {
    let previousPID: pid_t
    let background: Bool

    init?(arguments: [String]) {
        guard let i = arguments.firstIndex(of: "--clips-relaunch"), arguments.indices.contains(i + 2),
            let pid = pid_t(arguments[i + 1]), pid > 0, ["auto", "manual"].contains(arguments[i + 2])
        else { return nil }
        previousPID = pid
        background = arguments[i + 2] == "auto"
    }

    @MainActor static func open(_ app: InstalledApp, background: Bool) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = !background
        config.arguments = ["--clips-relaunch", String(getpid()), background ? "auto" : "manual"]
        let process = try await NSWorkspace.shared.openApplication(at: app.url, configuration: config)
        guard process.processIdentifier != getpid(), process.bundleIdentifier == app.identifier else {
            throw UpdateError.restart
        }
        for _ in 0..<150 {
            guard !process.isTerminated else { throw UpdateError.restart }
            if process.isFinishedLaunching { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw UpdateError.restart
    }
}
