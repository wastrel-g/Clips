import CryptoKit
import Foundation
import Security

// Maintainer tool. The app only needs the public key.
@main
enum SignUpdate {
    enum Failure: Error {
        case arguments, wrongKey, invalidBuild
        case keychain(OSStatus)
    }

    static func key(create: Bool) throws -> Curve25519.Signing.PrivateKey {
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.wstrl.Clips.release-signing.v1",
            kSecAttrAccount as String: "release",
            kSecAttrSynchronizable as String: false,
        ]
        var query = item
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecSuccess, let saved = value as? Data {
            return try Curve25519.Signing.PrivateKey(rawRepresentation: saved)
        }
        guard create, status == errSecItemNotFound else { throw Failure.keychain(status) }
        let key = Curve25519.Signing.PrivateKey()
        var attributes = item
        attributes[kSecAttrLabel as String] = "Clips release signing"
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attributes[kSecValueData as String] = key.rawRepresentation
        let result = SecItemAdd(attributes as CFDictionary, nil)
        guard result == errSecSuccess else { throw Failure.keychain(result) }
        return key
    }

    static func main() {
        do { try run() } catch {
            FileHandle.standardError.write(Data("Release signing failed (\(error))\n".utf8))
            exit(1)
        }
    }

    private static func run() throws {
        let args = CommandLine.arguments
        if args.count == 2, args[1] == "--create-key" || args[1] == "--public-key" {
            let key = try key(create: args[1] == "--create-key")
            print(key.publicKey.rawRepresentation.base64EncodedString())
            return
        }
        guard args.count == 4 else { throw Failure.arguments }
        let info = try Data(contentsOf: URL(fileURLWithPath: args[1]))
        guard let values = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
            let identifier = values["CFBundleIdentifier"] as? String, identifier == "dev.wstrl.Clips",
            let version = values["CFBundleShortVersionString"] as? String,
            let buildString = values["CFBundleVersion"] as? String, let build = Int(buildString),
            let pinned = values["ClipsUpdatePublicKey"] as? String
        else { throw Failure.invalidBuild }
        let signingKey = try key(create: false)
        let publicKey = signingKey.publicKey.rawRepresentation
        guard pinned == publicKey.base64EncodedString() else { throw Failure.wrongKey }
        let archive = try Data(contentsOf: URL(fileURLWithPath: args[2]))
        let release = AppRelease(
            identifier: identifier, version: version, build: build, size: archive.count,
            sha256: Data(SHA256.hash(data: archive)))
        let data = try release.signed(by: signingKey)
        guard
            try AppRelease.latest(
                from: data, key: publicKey, identifier: identifier, currentVersion: version, currentBuild: build) == nil
        else { throw Failure.invalidBuild }
        try data.write(to: URL(fileURLWithPath: args[3]), options: .atomic)
        print("Signed Clips \(version) build \(build)")
    }
}
