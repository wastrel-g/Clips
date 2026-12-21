import AppKit
import Security

struct InstalledApp: Equatable, Sendable {
    let url: URL
    let identifier: String
    let version: String
    let build: Int
    let key: Data

    static func supports(_ system: String, architecture: String, info: [String: Any]) -> Bool {
        let platforms = info["LSMinimumSystemVersionByArchitecture"] as? [String: String]
        guard let minimum = platforms?[architecture] ?? info["LSMinimumSystemVersion"] as? String else { return true }
        return system.compare(minimum, options: .numeric) != .orderedAscending
    }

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
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let system = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        guard Self.supports(system, architecture: architecture, info: values) else { throw UpdateError.unsupported }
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
@MainActor final class StagedUpdate {
    let current: InstalledApp
    let release: AppRelease
    let folder: URL
    private let candidate: URL
    private var swapped = false
    private var installedFileNumber: UInt64?
    private static func fileNumber(_ url: URL) throws -> UInt64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let number = attributes[.systemFileNumber] as? NSNumber else { throw UpdateError.location }
        return number.uint64Value
    }

    nonisolated init(archive: Data, current: InstalledApp, release: AppRelease) throws {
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

    nonisolated private static func validate(_ url: URL, release: AppRelease, key: Data) throws {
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
        installedFileNumber = try Self.fileNumber(candidate)
        let ticket = UpdateTicket(identifier: current.identifier, previous: getpid(), build: release.build)
        try JSONEncoder().encode(ticket).write(to: folder.appendingPathComponent("pending.json"), options: .atomic)
        guard renamex_np(candidate.path, current.url.path, UInt32(RENAME_SWAP)) == 0 else {
            throw UpdateError.install
        }
        swapped = true
    }

    func restore() throws {
        // Preserve the backup if a different application appeared at the destination.
        guard swapped, try Self.fileNumber(current.url) == installedFileNumber else { throw UpdateError.restart }
        let backup = try InstalledApp(at: candidate)
        guard backup.identifier == current.identifier, backup.key == current.key,
            backup.version == current.version, backup.build == current.build
        else { throw UpdateError.restart }
        try backup.verifySignature()
        guard renamex_np(candidate.path, current.url.path, UInt32(RENAME_SWAP)) == 0 else {
            throw UpdateError.restart
        }
        swapped = false
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("pending.json"))
    }

    func complete() {
        guard swapped else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    deinit {
        if !swapped { try? FileManager.default.removeItem(at: folder) }
    }
}

/// The retiring process stops its session but stays alive as an independent
/// supervisor until the replacement has opened the vault and created its menus.
private struct UpdateTicket: Codable, Equatable {
    let identifier: String
    let previous: pid_t
    let build: Int
}

struct UpdateRelaunch {
    let previousPID: pid_t
    let background: Bool
    private let transaction: UUID?
    var supervised: Bool { transaction != nil }
    init?(arguments: [String]) {
        guard let i = arguments.firstIndex(of: "--clips-relaunch"), arguments.indices.contains(i + 2),
            let pid = pid_t(arguments[i + 1]), pid > 0, ["auto", "manual"].contains(arguments[i + 2])
        else { return nil }
        previousPID = pid
        background = arguments[i + 2] == "auto"
        if arguments.indices.contains(i + 3), arguments[i + 3] == "--transaction" {
            guard arguments.indices.contains(i + 4), let id = UUID(uuidString: arguments[i + 4]) else { return nil }
            transaction = id
        } else {
            transaction = nil
        }
    }

    private func verifiedDirectory() throws -> URL {
        guard let transaction else { throw UpdateError.invalid }
        let current = try InstalledApp(at: Bundle.main.bundleURL)
        let dir = current.url.deletingLastPathComponent().appendingPathComponent(
            ".Clips-" + transaction.uuidString, isDirectory: true)
        guard try dir.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw UpdateError.location
        }
        let ticket = try JSONDecoder().decode(
            UpdateTicket.self, from: Data(contentsOf: dir.appendingPathComponent("pending.json")))
        let backup = try InstalledApp(at: dir.appendingPathComponent("Clips.app"))
        guard ticket == UpdateTicket(identifier: current.identifier, previous: previousPID, build: current.build),
            current.key == backup.key, current.identifier == backup.identifier, backup.build < current.build,
            getpgid(previousPID) != -1
        else { throw UpdateError.invalid }
        return dir
    }
    func validate() throws { if supervised { _ = try verifiedDirectory() } }
    func acknowledge() throws {
        guard supervised else { return }
        let dir = try verifiedDirectory()
        try Data(String(getpid()).utf8).write(to: dir.appendingPathComponent("ready"), options: .withoutOverwriting)
    }

    // A receipt alone is not final. A crash before the previous process sees
    // it must leave the entire old database usable, even after acknowledgement.
    func waitForHandover() async throws {
        guard let transaction else { return }
        let folder = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(
            ".Clips-" + transaction.uuidString)
        for _ in 0..<1200 {
            if getpgid(previousPID) == -1 && errno == ESRCH { return }
            if !FileManager.default.fileExists(atPath: folder.path) { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw UpdateError.restart
    }

    @MainActor static func open(_ stage: StagedUpdate, background: Bool) async throws {
        let config = NSWorkspace.OpenConfiguration()
        let app = stage.current
        let ticket = String(stage.folder.lastPathComponent.dropFirst(".Clips-".count))
        config.createsNewApplicationInstance = true
        config.activates = !background
        config.arguments = [
            "--clips-relaunch", String(getpid()), background ? "auto" : "manual", "--transaction", ticket,
        ]
        let process = try await NSWorkspace.shared.openApplication(at: app.url, configuration: config)
        let pid = process.processIdentifier
        guard pid > 0, pid != getpid(), process.bundleIdentifier == app.identifier else { throw UpdateError.restart }
        func exited() -> Bool { process.isTerminated || (getpgid(pid) == -1 && errno == ESRCH) }
        let receipt = stage.folder.appendingPathComponent("ready")
        #if UPDATE_CHECK
            let attempts = 40
        #else
            let attempts = 1200
        #endif
        for _ in 0..<attempts {
            guard !exited() else { throw UpdateError.restart }
            if process.isFinishedLaunching, (try? Data(contentsOf: receipt)) == Data(String(pid).utf8) { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        // Limit termination strictly to the instance just started by this operation.
        if !exited() {
            process.terminate()
            for _ in 0..<20 where !exited() { try? await Task.sleep(nanoseconds: 50_000_000) }
            if !exited() { process.forceTerminate() }
            for _ in 0..<40 where !exited() { try? await Task.sleep(nanoseconds: 50_000_000) }
        }
        throw UpdateError.restart
    }
}
