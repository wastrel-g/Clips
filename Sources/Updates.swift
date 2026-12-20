import AppKit
import Security

struct ReleaseFile {
    let url: URL
    let version: String
    let build: Int

    static func latest(in directory: URL, identifier: String, current: Int) throws -> ReleaseFile? {
        guard directory.isFileURL else { throw Issue.invalidUpdate }
        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])
        var best: ReleaseFile?
        for url in files where url.pathExtension.lowercased() == "app" {
            guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true else { continue }
            let plist = url.appendingPathComponent("Contents/Info.plist")
            guard let size = (try? plist.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
                size < 128 * 1024, let data = try? Data(contentsOf: plist),
                let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                info["CFBundleIdentifier"] as? String == identifier, let text = info["CFBundleVersion"] as? String,
                let number = Int(text), number > (best?.build ?? current),
                let name = info["CFBundleShortVersionString"] as? String, name.count <= 32
            else { continue }
            var code: SecStaticCode?
            guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
                let code, SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess
            else { throw Issue.invalidUpdate }
            best = ReleaseFile(url: url, version: name, build: number)
        }
        return best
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
            let result = Result { try ReleaseFile.latest(in: directory, identifier: identifier, current: number) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.checkingUpdate = false
                guard directory == self.prefs.updateDirectory else { return }
                self.prefs.lastChecked = Date()
                switch result {
                case .success(let release):
                    guard let release else {
                        self.updateSummary = localized(
                            "В папке нет более новой версии", "No newer version in this folder")
                        return
                    }
                    let summary = localized("Доступна версия ", "New version available ") + release.version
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
