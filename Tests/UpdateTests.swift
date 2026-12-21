import CryptoKit
import Foundation

@MainActor
func checkReleaseUpdates(_ directory: URL) throws {
    let about = SettingsView.aboutVersion(["CFBundleShortVersionString": "1.1.0", "CFBundleVersion": "6"])
    try expect(about.label == "1.1.0", "About shows just the version")
    try expect(about.copy == "1.1.0 (6)", "Copy version keeps the build for support")
    let noBuild = SettingsView.aboutVersion(["CFBundleShortVersionString": "1.1.1"])
    try expect(noBuild.label == "1.1.1" && noBuild.copy == noBuild.label, "no placeholder build")

    let signer = Curve25519.Signing.PrivateKey()
    let publicKey = signer.publicKey.rawRepresentation
    let bundleID = "test.Clips"
    let bytes = Data("Example archive".utf8)
    func release(_ version: String = "1.0.10", build: Int = 11) -> AppRelease {
        AppRelease(
            identifier: bundleID, version: version, build: build, size: bytes.count,
            sha256: Data(SHA256.hash(data: bytes)))
    }
    let item = release()
    let feed = try item.signed(by: signer)
    func read(_ data: Data, id: String = "test.Clips") throws -> AppRelease? {
        try AppRelease.latest(from: data, key: publicKey, identifier: id, currentVersion: "1.0.9", currentBuild: 10)
    }
    try expect(try read(feed) == item, "numeric patch comparison")
    let previous = try release("1.1.0", build: 6).signed(by: signer)
    try expect(
        try AppRelease.latest(
            from: previous, key: publicKey, identifier: bundleID, currentVersion: "1.1.1", currentBuild: 7) == nil,
        "signed earlier channel is never offered to a newer manual installation")
    try mustFail("verify the signature even when no upgrade could be offered") {
        _ = try AppRelease.latest(
            from: previous, key: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation,
            identifier: bundleID, currentVersion: "1.1.1", currentBuild: 7)
    }
    try expect(try read(release("1.0.9", build: 10).signed(by: signer)) == nil, "exact installed version")
    try expect(
        item.archive.absoluteString == "https://github.com/wastrel-g/Clips/releases/download/v1.0.10/Clips.zip",
        "archive URL is pinned to the signed release")
    try expect(ReleaseDownload.allowed(AppRelease.feed) && ReleaseDownload.allowed(item.archive), "official GitHub URL")
    for destination in [
        "http://github.com/wastrel-g/Clips/releases/", "https://github.com/other/Clips/releases/",
        "https://github.com.example.com/wastrel-g/Clips/releases/", "file:///tmp/archive.zip",
        "https://release-assets.githubusercontent.com.example.org/file",
        "https://github.com:8080/wastrel-g/Clips/releases/",
    ] {
        try expect(!ReleaseDownload.allowed(try unwrap(URL(string: destination))), "reject unexpected redirects")
    }
    try mustFail("other app") { _ = try read(feed, id: "another.bundle") }
    try mustFail("other signing key") { _ = try read(item.signed(by: Curve25519.Signing.PrivateKey())) }
    try mustFail("unsigned feed") { _ = try read(JSONEncoder().encode(item)) }
    try mustFail("empty feed") { _ = try read(Data()) }
    try mustFail("oversized feed") { _ = try read(Data(count: AppRelease.maxFeedSize + 1)) }
    for (version, build) in [
        ("1.0.8", 11), ("1.0.10", 10), ("1.0.10", 9), ("1.0.9", 11), ("1.0.11-beta", 12),
        ("1.0.12/../../foo", 13), ("1.0.010", 14), ("1.1", 15),
    ] {
        try mustFail("reject invalid or older release") {
            _ = try read(release(version, build: build).signed(by: signer))
        }
    }
    var changed = bytes
    changed[0] ^= 0x40
    try item.verify(bytes)
    try mustFail("wrong archive digest") { try item.verify(changed) }
    try mustFail("truncated archive") { try item.verify(bytes.dropLast()) }
    try expect(UpdateRelaunch(arguments: ["Clips", "--clips-relaunch"]) == nil, "ignore incomplete relaunch")
    try expect(
        UpdateRelaunch(arguments: ["Clips", "--clips-relaunch", "-1", "manual"]) == nil, "ignore invalid parent")
    let name = "dev.wstrl.Clips.tests." + UUID().uuidString
    let defaults = try unwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let root = directory.appendingPathComponent("source/Clips.app")
    let contents = root.appendingPathComponent("Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let values = [
        "CFBundleExecutable": "Clips", "CFBundlePackageType": "APPL", "CFBundleIdentifier": bundleID,
        "CFBundleShortVersionString": "1.0.9", "CFBundleVersion": "10",
        "ClipsUpdatePublicKey": publicKey.base64EncodedString(),
    ]
    try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        .write(to: contents.appendingPathComponent("Info.plist"))
    let installed = try InstalledApp(at: root)
    try mustFail("reject corrupted archive before creating a staging directory") {
        _ = try StagedUpdate(archive: changed, current: installed, release: item)
    }
    try expect(
        try FileManager.default.contentsOfDirectory(atPath: root.deletingLastPathComponent().path) == ["Clips.app"],
        "bad archive left installation unchanged")

    var requests = [URL]()
    var response = feed
    let updater = AppUpdater(defaults: defaults, current: installed) { url, _ in
        requests.append(url)
        if url == item.archive { return changed }
        if response.isEmpty { throw URLError(.notConnectedToInternet) }
        return response
    }
    func settle() throws {
        let until = Date().addingTimeInterval(4)
        while updater.status.busy && Date() < until {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        try expect(!updater.status.busy, "update operation finished")
    }
    updater.tick()
    try expect(!updater.automatic && requests.isEmpty && updater.status == .idle, "opt in before any network access")
    updater.check()
    updater.check()
    try settle()
    try expect(updater.status == .available(item) && requests == [AppRelease.feed], "one check, no automatic download")
    updater.download()
    updater.download()
    try settle()
    try expect(updater.status == .failed(.invalid) && requests.last == item.archive, "damaged update reported")
    response = Data()
    updater.check()
    try settle()
    try expect(updater.status == .failed(.connection), "network errors cannot report up to date")
    response = try release("1.0.9", build: 10).signed(by: signer)
    updater.setAutomatic(true)
    try settle()
    try expect(updater.status == .current, "background check reports current version")
    let count = requests.count
    updater.tick(now: Date().addingTimeInterval(3600))
    try expect(!updater.status.busy && requests.count == count, "no repeated check inside the daily interval")
    let other = AppUpdater(defaults: defaults, current: installed) { _, _ in throw UpdateError.connection }
    other.tick()
    try expect(other.automatic && !other.status.busy, "preference and check time survive a restart")
    updater.tick(now: Date().addingTimeInterval(86401))
    try settle()
    try expect(requests.count == count + 1, "check again when due")
    updater.setAutomatic(false)
    updater.setAutomatic(true)
    updater.setAutomatic(false)
    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    try expect(updater.status == .idle && !updater.automatic, "disable cancels a pending background check")
    try expect(
        UpdateRelaunch(arguments: ["Clips", "--clips-relaunch", "123", "auto"])?.background == true, "background mode")
}
