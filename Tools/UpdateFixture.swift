import CryptoKit
import Foundation

// Prepare two independently built test applications with a throwaway signing key.
@main
enum UpdateFixture {
    static func run(_ binary: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateError.install }
    }

    // Launch Services does not pass our stdin across a supervised restart.
    // Keep a FIFO open for both copies. Only its name exists on disk. A bounded
    // supply covers the initial open, restart, verification and rollback.
    private static func launch(_ root: URL) throws {
        let path = root.appendingPathComponent("storage.pipe").path
        guard mkfifo(path, 0o600) == 0 else { throw UpdateError.location }
        defer { unlink(path) }
        let fd = open(path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw UpdateError.location }
        let pipe = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? pipe.close() }
        let key = SymmetricKey(size: .bits256)
        let bytes = key.withUnsafeBytes { Data($0) }
        for _ in 0..<8 { try pipe.write(contentsOf: bytes) }
        try run("/usr/bin/open", ["-n", "-g", root.appendingPathComponent("Applications/Clips.app").path])
        let result = root.appendingPathComponent("result").path
        for _ in 0..<(root.lastPathComponent == "interactive" ? 3200 : 450) {
            if FileManager.default.fileExists(atPath: result) { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    @MainActor static func main() throws {
        let args = CommandLine.arguments
        let fs = FileManager.default
        let root = URL(fileURLWithPath: args[1], isDirectory: true)
        if args.count == 3 && args[2] == "--run" {
            try launch(root)
            return
        }
        let from110 = root.lastPathComponent.hasSuffix("110")
        let from111 = root.lastPathComponent.hasSuffix("111")
        let from112 = root.lastPathComponent.hasSuffix("112")
        let from113 = root.lastPathComponent.hasSuffix("113")
        let from114 = root.lastPathComponent.hasSuffix("114")
        let patch = from114 ? 4 : (from113 ? 3 : (from112 ? 2 : (from111 ? 1 : 0)))
        let key = Curve25519.Signing.PrivateKey()
        try fs.createDirectory(at: root, withIntermediateDirectories: true)
        let id = "dev.wstrl.Clips.updatecheck." + UUID().uuidString
        let template = try Data(contentsOf: URL(fileURLWithPath: "Resources/Info.plist"))
        for (index, directory) in ["Applications", "release"].enumerated() {
            let folder = root.appendingPathComponent(directory)
            let app = folder.appendingPathComponent("Clips.app")
            let contents = app.appendingPathComponent("Contents")
            try fs.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
            try fs.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
            let resources = URL(fileURLWithPath: "Resources", isDirectory: true)
            for directory in try fs.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)
            where directory.pathExtension == "lproj" {
                try fs.copyItem(
                    at: directory, to: contents.appendingPathComponent("Resources/" + directory.lastPathComponent))
            }
            let executable = contents.appendingPathComponent("MacOS/Clips")
            try fs.copyItem(at: URL(fileURLWithPath: args[index + 2]), to: executable)
            try fs.copyItem(
                at: URL(fileURLWithPath: "build/Clips.icns"),
                to: contents.appendingPathComponent("Resources/Clips.icns"))
            guard var values = try PropertyListSerialization.propertyList(from: template, format: nil) as? [String: Any]
            else { throw UpdateError.invalid }
            let modern = from110 || from111 || from112 || from113 || from114
            let version = modern ? "1.1.\(index + patch)" : "1.0.\(index + 2)"
            let build = index + (modern ? 6 + patch : 3)
            values["CFBundleIdentifier"] = id
            values["CFBundleName"] = "Clips Update Check"
            values["CFBundleDisplayName"] = "Clips Update Check"
            values["CFBundleShortVersionString"] = version
            values["CFBundleVersion"] = String(build)
            values["ClipsUpdatePublicKey"] = key.publicKey.rawRepresentation.base64EncodedString()
            try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
            try run("/usr/bin/codesign", ["--force", "--options", "runtime", "--timestamp=none", "-s", "-", app.path])
            if index == 1 {
                let zip = folder.appendingPathComponent("Clips.zip")
                try run("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path, zip.path])
                let data = try Data(contentsOf: zip)
                let release = AppRelease(
                    identifier: id, version: version, build: build, size: data.count,
                    sha256: Data(SHA256.hash(data: data)))
                try release.signed(by: key).write(to: folder.appendingPathComponent("Clips-update.json"))
                let installed = try InstalledApp(at: root.appendingPathComponent("Applications/Clips.app"))
                let staged = try StagedUpdate(archive: data, current: installed, release: release)
                try staged.replace()
                guard try InstalledApp(at: installed.url).version == version else { throw UpdateError.install }
                try staged.restore()
                guard try InstalledApp(at: installed.url) == installed else { throw UpdateError.restart }
                print("PASS atomic replacement and rollback in an isolated folder")
            }
        }
    }
}
