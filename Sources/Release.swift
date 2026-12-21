import CryptoKit
import Foundation

enum UpdateError: Error, Equatable {
    case connection, invalid, location, install, restart, save, unsupported, notReady
}

struct AppRelease: Codable, Equatable, Sendable {
    let identifier: String
    let version: String
    let build: Int
    let size: Int
    let sha256: Data

    static let feed = URL(string: "https://github.com/wastrel-g/Clips/releases/latest/download/Clips-update.json")!
    static let maxFeedSize = 8192
    static let maxArchiveSize = 64 * 1024 * 1024

    var archive: URL {
        URL(string: "https://github.com/wastrel-g/Clips/releases/download/v\(version)/Clips.zip")!
    }
    private struct Signed: Codable {
        let payload: Data
        let signature: Data
    }

    func signed(by key: Curve25519.Signing.PrivateKey) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payload = try encoder.encode(self)
        return try encoder.encode(Signed(payload: payload, signature: key.signature(for: payload)))
    }

    private static func components(_ version: String) throws -> [Int] {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw UpdateError.invalid }
        return try parts.map { part in
            guard part.count <= 9, let n = Int(part), n >= 0, String(n) == part else { throw UpdateError.invalid }
            return n
        }
    }

    static func latest(
        from data: Data, key: Data, identifier: String, currentVersion: String, currentBuild: Int
    ) throws -> Self? {
        // Verify the exact signed bytes before trusting the version, size or archive digest.
        guard data.count <= maxFeedSize,
            let envelope = try? JSONDecoder().decode(Signed.self, from: data),
            let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
            publicKey.isValidSignature(envelope.signature, for: envelope.payload),
            let release = try? JSONDecoder().decode(Self.self, from: envelope.payload),
            release.identifier == identifier, release.sha256.count == 32,
            (1...maxArchiveSize).contains(release.size), release.build > 0, currentBuild > 0
        else { throw UpdateError.invalid }
        let current = try components(currentVersion)
        let offered = try components(release.version)
        if current == offered && currentBuild == release.build { return nil }
        // A manually installed release may be ahead of the signed channel.
        // Never install it backwards or poll hourly as if verification failed.
        if release.build < currentBuild && offered.lexicographicallyPrecedes(current) { return nil }
        guard release.build > currentBuild, current.lexicographicallyPrecedes(offered) else {
            throw UpdateError.invalid
        }
        return release
    }

    func verify(_ data: Data) throws {
        guard data.count == size, Data(SHA256.hash(data: data)) == sha256 else { throw UpdateError.invalid }
    }
}
