import AppKit

// Compiled into the isolated installer check only. No path to /Applications is used.
extension InstallController {
    func startCheck() {
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            if let i = CommandLine.arguments.firstIndex(of: "--check") {
                let folder = URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true)
                Task { @MainActor in
                    do {
                        try await self.exercise(folder)
                        NSApp.terminate(nil)
                    } catch {
                        print("Installer checks failed", error)
                        try? FileManager.default.removeItem(at: self.destination)
                        exit(1)
                    }
                }
            }
        } catch { exit(1) }
    }

    private func snapshot(_ output: URL, name: String) throws {
        guard let view = window.contentView else { throw InstallIssue.copy }
        view.layoutSubtreeIfNeeded()
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw InstallIssue.copy }
        view.cacheDisplay(in: view.bounds, to: image)
        guard let png = image.representation(using: .png, properties: [:]) else { throw InstallIssue.copy }
        try png.write(to: output.appendingPathComponent(name + ".png"))
    }

    private func exercise(_ output: URL) async throws {
        let fs = FileManager.default
        try fs.createDirectory(at: output, withIntermediateDirectories: true)
        let size = NSSize(width: InstallerDesign.width, height: InstallerDesign.height)
        let fields = window.contentView?.subviews.compactMap { $0 as? NSTextField } ?? []
        guard !window.styleMask.contains(.resizable), window.contentMinSize == size, window.contentMaxSize == size,
            let surface = window.contentView, surface.bounds.size == size,
            let label = fields.first(where: { $0.stringValue == "Created by wstrl" }),
            !label.isHidden, surface.bounds.insetBy(dx: 10, dy: 10).contains(label.frame),
            label.frame.width >= label.intrinsicContentSize.width
        else { throw InstallIssue.damaged }
        try snapshot(output, name: "installer")
        let contents = try InstallPayload.packaged()
        let invalid = InstallPayload(archive: contents.archive, digest: "wrong")
        do {
            _ = try invalid.install(in: destination)
            throw InstallIssue.copy
        } catch InstallIssue.damaged {}
        guard try fs.contentsOfDirectory(atPath: destination.path).isEmpty else { throw InstallIssue.copy }
        let button = surface.subviews.compactMap { $0 as? NSButton }.first { $0.keyEquivalent == "\r" }
        guard let button, button.isEnabled else { throw InstallIssue.copy }
        button.performClick(nil)
        guard busy, !windowShouldClose(window) else { throw InstallIssue.copy }
        let end = Date().addingTimeInterval(10)
        while busy && Date() < end { try await Task.sleep(nanoseconds: 20_000_000) }
        guard let target = installed, target == destination.appendingPathComponent("Clips.app", isDirectory: true)
        else { throw InstallIssue.copy }
        try InstallPayload.validate(target)
        try snapshot(output, name: "installer-done")
        let file = target.appendingPathComponent("Contents/MacOS/Clips")
        let original = try Data(contentsOf: file)
        do {
            _ = try contents.install(in: destination)
            throw InstallIssue.copy
        } catch InstallIssue.occupied {}
        guard try fs.contentsOfDirectory(atPath: destination.path) == ["Clips.app"],
            original == (try Data(contentsOf: file))
        else { throw InstallIssue.copy }
        print("PASS installer size, credit, damaged archive, install, signature, duplicate and cleanup")
    }
}
