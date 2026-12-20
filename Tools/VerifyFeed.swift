import Foundation

// Public verification only. This command never reads a Keychain item.
@main
struct VerifyFeed {
    static func main() {
        do { try run() } catch {
            FileHandle.standardError.write(Data("Could not verify release files (\(error))\n".utf8))
            exit(1)
        }
    }

    private static func run() throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 3 else { throw UpdateError.invalid }
        let info = try Data(contentsOf: URL(fileURLWithPath: arguments[1]))
        let base = URL(fileURLWithPath: arguments[2], isDirectory: true)
        guard let values = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
            let identifier = values["CFBundleIdentifier"] as? String, identifier == "dev.wstrl.Clips",
            let version = values["CFBundleShortVersionString"] as? String,
            let number = values["CFBundleVersion"] as? String, let build = Int(number),
            let pinned = values["ClipsUpdatePublicKey"] as? String, let key = Data(base64Encoded: pinned),
            let release = try AppRelease.latest(
                from: Data(contentsOf: base.appendingPathComponent("Clips-update.json")),
                key: key, identifier: identifier, currentVersion: "1.0.2", currentBuild: 3),
            release.version == version, release.build == build
        else { throw UpdateError.invalid }
        try release.verify(Data(contentsOf: base.appendingPathComponent("Clips.zip")))
        print("Verified signed update for Clips \(version) build \(build)")
    }
}
