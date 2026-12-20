import AppKit
import Security

struct ReleaseFile {
    let url: URL
    let version: String
    let build: Int

    static func latest(in directory: URL, identifier: String, current: Int) throws -> ReleaseFile? {
        let scan = try scan(in: directory, identifier: identifier, current: current)
        if scan.best == nil && scan.skipped > 0 { throw Issue.invalidUpdate }
        return scan.best
    }
    static func scan(in directory: URL, identifier: String, current: Int) throws -> (best: ReleaseFile?, skipped: Int) {
        guard directory.isFileURL else { throw Issue.invalidUpdate }
        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])
        var best: ReleaseFile?
        var skipped = 0
        for url in files where url.pathExtension.lowercased() == "app" {
            guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true else { continue }
            let plist = url.appendingPathComponent("Contents/Info.plist")
            guard let size = (try? plist.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
                size < 128 * 1024, let data = try? Data(contentsOf: plist),
                let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                info["CFBundleIdentifier"] as? String == identifier, let text = info["CFBundleVersion"] as? String,
                let number = Int(text), number > current,
                let name = info["CFBundleShortVersionString"] as? String, name.count <= 32
            else { continue }
            do {
                let app = try InstalledApp(at: url)
                guard app.identifier == identifier, app.build == number, app.version == name else {
                    throw Issue.invalidUpdate
                }
                try app.verifySignature()
            } catch {
                skipped += 1
                continue
            }
            guard number > (best?.build ?? current) else { continue }
            best = ReleaseFile(url: url, version: name, build: number)
        }
        return (best, skipped)
    }
}

extension Session {
    func chooseUpdateFolder() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = false
        picker.prompt = localized("Выбрать", "Choose")
        guard picker.runModal() == .OK, let url = picker.url else { return }
        prefs.updateDirectory = url
        prefs.lastChecked = nil
        updateSummary = nil
    }
    func checkUpdates(manual: Bool) {
        guard !checkingUpdate, !demo else { return }
        if prefs.updateDirectory == nil && manual { chooseUpdateFolder() }
        guard let directory = prefs.updateDirectory, let identifier = Bundle.main.bundleIdentifier,
            let version = Bundle.main.infoDictionary?["CFBundleVersion"] as? String, let number = Int(version)
        else { return }
        checkingUpdate = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result { try ReleaseFile.scan(in: directory, identifier: identifier, current: number) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.checkingUpdate = false
                guard directory == self.prefs.updateDirectory else { return }
                self.prefs.lastChecked = Date()
                switch result {
                case .success(let scan):
                    let skipped =
                        scan.skipped == 0
                        ? ""
                        : localized(
                            "\nПропущено непригодных сборок   \(scan.skipped)",
                            "\nSkipped invalid builds   \(scan.skipped)")
                    guard let release = scan.best else {
                        self.updateSummary =
                            localized(
                                "В папке нет более новой версии", "No newer version in this folder") + skipped
                        return
                    }
                    let summary = localized("Доступна версия ", "New version available ") + release.version + skipped
                    self.updateSummary = summary
                    if manual {
                        let dialog = NSAlert()
                        dialog.messageText = summary
                        dialog.informativeText = localized(
                            "Устанавливайте только сборки из доверенного источника",
                            "Only install builds from a trusted source")
                        dialog.addButton(withTitle: localized("Показать в Finder", "Show in Finder"))
                        dialog.addButton(withTitle: localized("Позже", "Later"))
                        if dialog.runModal() == .alertFirstButtonReturn {
                            NSWorkspace.shared.activateFileViewerSelecting([release.url])
                        }
                    } else {
                        self.notify(summary)
                    }
                case .failure: self.updateSummary = Issue.invalidUpdate.errorDescription
                }
            }
        }
    }
}
