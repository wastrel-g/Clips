import CryptoKit
import Foundation

// Compile twice. The retiring binary must open the real on-disk formats without migration.
@main
struct RollbackCheck {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let database = root.appendingPathComponent("fixture.sqlite")
        let config = root.appendingPathComponent("preferences.json")
        #if RETIRING
            let bytes = FileHandle.standardInput.readData(ofLength: 32)
            guard bytes.count == 32 else { throw Issue.read }
            let key = SymmetricKey(data: bytes)
            let library = try Library(Vault(url: database, key: key))
            let preferences = try JSONDecoder().decode([Preferences].self, from: Data(contentsOf: config))
            let folders = try library.folders()
            guard preferences.count == 10, preferences.allSatisfy({ $0.maxItems == 213 }),
                preferences[0].language == .automatic, preferences[1].language == .ru, preferences[2].language == .en,
                preferences.dropFirst(3).allSatisfy({ $0.language == .automatic }),
                !library.recovering, let clip = library.records.first, clip.isPinned,
                try library.payload(clip.id).text == "sample", folders.first?.snippets.first?.text == "test"
            else { throw Issue.read }
            print("PASS 1.0.4 read preferences, pinned history and snippets")
        #else
            let key = SymmetricKey(size: .bits256)
            try autoreleasepool {
                let library = try Library(Vault(url: database, key: key))
                var item = Snippet(name: "A", text: "test")
                item.shortcut = KeyChord(code: 14, flags: KeyChord.ctrl | KeyChord.opt)
                try library.saveFolders([Folder(name: "Samples", snippets: [item])])
                var body = Payload(text: "sample")
                body.items[0].append(Flavor("public.html", Data("<b>sample</b>".utf8)))
                let p = Preferences()
                try library.insert(body, prefs: p)
                guard let clip = library.records.first else { throw Issue.storage }
                try library.setPinned(true, captureID: clip.captureID, prefs: p)
                let profiles = Language.allCases.map { language in
                    var prefs = p
                    prefs.maxItems = 213
                    prefs.language = language
                    return prefs
                }
                try JSONEncoder().encode(profiles).write(to: config)
            }
            // Let the retiring process read only after the writer has closed.
            let input = Pipe()
            let reader = Process()
            reader.executableURL = URL(fileURLWithPath: CommandLine.arguments[2])
            reader.arguments = [root.path]
            reader.standardInput = input
            try reader.run()
            try input.fileHandleForWriting.write(contentsOf: key.withUnsafeBytes { Data($0) })
            try input.fileHandleForWriting.close()
            reader.waitUntilExit()
            guard reader.terminationReason == .exit, reader.terminationStatus == 0 else { throw Issue.read }
        #endif
    }
}
