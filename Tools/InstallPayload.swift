import CryptoKit
import Foundation
import Security

enum InstallIssue: Error {
    case damaged, occupied, permission, copy
}

/// The app stays inside its signed archive until the user chooses to install it.
struct InstallPayload {
    let archive: URL
    let digest: String
    static let applications = URL(fileURLWithPath: "/Applications", isDirectory: true)

    static func packaged() throws -> Self {
        guard let source = Bundle.main.url(forResource: "Clips", withExtension: "zip"),
            let expected = Bundle.main.object(forInfoDictionaryKey: "ClipsArchiveSHA256") as? String
        else { throw InstallIssue.damaged }
        return Self(archive: source, digest: expected)
    }

    static func validate(_ url: URL) throws {
        let flags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures | kSecCSStrictValidate))
        var code: SecStaticCode?
        guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
            SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
            SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess,
            Bundle(url: url)?.bundleIdentifier == "dev.wstrl.Clips"
        else { throw InstallIssue.damaged }
    }

    func install(in folder: URL) throws -> URL {
        let fs = FileManager.default
        let destination = folder.appendingPathComponent("Clips.app", isDirectory: true)
        guard !fs.fileExists(atPath: destination.path) else { throw InstallIssue.occupied }
        guard let data = try? Data(contentsOf: archive),
            SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest
        else { throw InstallIssue.damaged }
        guard fs.isWritableFile(atPath: folder.path) else { throw InstallIssue.permission }

        // Stage on the destination volume. Never replace an existing application, even on a race.
        let stage = folder.appendingPathComponent(".Clips-" + UUID().uuidString, isDirectory: true)
        do {
            try fs.createDirectory(
                at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch { throw InstallIssue.permission }
        defer { try? fs.removeItem(at: stage) }
        let unpack = Process()
        unpack.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unpack.arguments = ["-x", "-k", archive.path, stage.path]
        unpack.standardInput = FileHandle.nullDevice
        unpack.standardOutput = FileHandle.nullDevice
        unpack.standardError = FileHandle.nullDevice
        try unpack.run()
        unpack.waitUntilExit()
        guard unpack.terminationStatus == 0 else { throw InstallIssue.damaged }
        let source = stage.appendingPathComponent("Clips.app", isDirectory: true)
        try Self.validate(source)
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw InstallIssue.occupied }
            if errno == EACCES || errno == EPERM { throw InstallIssue.permission }
            #if INSTALLER_TEST
                let code = errno
                print("Installer result rename", NSPOSIXErrorDomain, code)
            #endif
            throw InstallIssue.copy
        }
        return destination
    }
}
