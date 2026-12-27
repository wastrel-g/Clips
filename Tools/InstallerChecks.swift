import AppKit

// Compiled into the isolated installer check only. No path to /Applications is used.
extension InstallController {
    func startCheck() {
        do {
            let personal = CommandLine.arguments.contains("personal")
            try FileManager.default.createDirectory(
                at: personal ? root : destination, withIntermediateDirectories: true)
            if let i = CommandLine.arguments.firstIndex(of: "--check") {
                let folder = URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true)
                Task { @MainActor in
                    do {
                        try await self.exercise(
                            folder, language: CommandLine.arguments[i + 2], action: CommandLine.arguments[i + 3])
                        NSApp.terminate(nil)
                    } catch {
                        let cause = error as NSError
                        print(
                            "Installer checks failed", CommandLine.arguments[i + 2], CommandLine.arguments[i + 3],
                            self.checkStage, cause.domain, cause.code)
                        try? FileManager.default.removeItem(at: self.root)
                        exit(1)
                    }
                }
            }
        } catch {
            let cause = error as NSError
            print("Installer checks failed", checkStage, cause.domain, cause.code)
            try? FileManager.default.removeItem(at: root)
            exit(1)
        }
    }

    private func snapshot(_ output: URL, name: String) throws {
        checkStage = "snapshot-view"
        guard let view = window.contentView else { throw InstallIssue.copy }
        view.layoutSubtreeIfNeeded()
        checkStage = "snapshot-bitmap"
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw InstallIssue.copy }
        view.cacheDisplay(in: view.bounds, to: image)
        checkStage = "snapshot-png"
        guard let png = image.representation(using: .png, properties: [:]) else { throw InstallIssue.copy }
        checkStage = "snapshot-write"
        try png.write(to: output.appendingPathComponent(name + ".png"))
    }

    private func exercise(_ output: URL, language: String, action: String) async throws {
        let personal = action == "personal"
        let suffix = (language == "en" ? "" : "-" + language) + (personal ? "-personal" : "")
        let folder = personal ? home.appendingPathComponent("Applications", isDirectory: true) : destination
        let fs = FileManager.default
        try fs.createDirectory(at: output, withIntermediateDirectories: true)
        checkStage = "geometry"
        let size = NSSize(width: InstallerDesign.width, height: InstallerDesign.height)
        let fields = window.contentView?.subviews.compactMap { $0 as? NSTextField } ?? []
        guard !window.styleMask.contains(.resizable), window.contentMinSize == size, window.contentMaxSize == size,
            let surface = window.contentView, surface.bounds.size == size,
            let label = fields.first(where: { $0.stringValue == "Created by wstrl" }),
            !label.isHidden, surface.bounds.insetBy(dx: 10, dy: 10).contains(label.frame),
            label.frame.width >= label.intrinsicContentSize.width,
            (label.frame.midX < surface.bounds.midX) == (language == "fa")
        else { throw InstallIssue.damaged }
        checkStage = "language"
        guard Language.resolved.rawValue == language,
            window.title == InstallerDesign.heading,
            fields.contains(where: {
                $0.stringValue == InstallerDesign.hint && $0.stringValue.contains("Return")
                    && (language != "fa" || $0.baseWritingDirection == .rightToLeft)
            }),
            fields.allSatisfy({ $0.frame.width >= $0.intrinsicContentSize.width }),
            Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                == tr("clips.installer")
        else { throw InstallIssue.damaged }
        try snapshot(output, name: "installer" + suffix)
        checkStage = "payload"
        let contents = try InstallPayload.packaged()
        checkStage = "reject-corrupt"
        let invalid = InstallPayload(archive: contents.archive, digest: "wrong")
        do {
            _ = try invalid.install(in: destination)
            throw InstallIssue.copy
        } catch InstallIssue.damaged {}
        checkStage = "cleanup-corrupt"
        guard try fs.contentsOfDirectory(atPath: (personal ? root : destination).path).isEmpty else {
            throw InstallIssue.copy
        }
        checkStage = "return-button"
        let button = surface.subviews.compactMap { $0 as? NSButton }.first { $0.keyEquivalent == "\r" }
        guard let button, button.isEnabled,
            let source = surface.subviews.compactMap({ $0 as? NSImageView }).first,
            (source.frame.midX > button.frame.midX) == (language == "fa")
        else { throw InstallIssue.copy }
        let end = Date().addingTimeInterval(15)
        checkStage = "trigger"
        switch action {
        case "return":
            guard
                let key = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36),
                window.performKeyEquivalent(with: key)
            else { throw InstallIssue.copy }
        case "drag":
            guard let tile = surface.subviews.compactMap({ $0 as? NSImageView }).first else { throw InstallIssue.copy }
            func mouse(_ type: NSEvent.EventType, _ view: NSView) throws -> NSEvent {
                let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
                guard
                    let event = NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
                else { throw InstallIssue.copy }
                return event
            }
            tile.mouseDown(with: try mouse(.leftMouseDown, tile))
            tile.mouseDragged(with: try mouse(.leftMouseDragged, button))
            tile.mouseUp(with: try mouse(.leftMouseUp, button))
        case "personal":
            button.performClick(nil)
            while window.attachedSheet == nil && Date() < end { try await Task.sleep(nanoseconds: 20_000_000) }
            guard let sheet = window.attachedSheet, !busy, installed == nil else { throw InstallIssue.permission }
            window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
            while !busy && installed == nil && Date() < end { try await Task.sleep(nanoseconds: 20_000_000) }
        default: throw InstallIssue.copy
        }
        checkStage = "busy"
        guard (busy && !windowShouldClose(window)) || (personal && installed != nil) else { throw InstallIssue.copy }
        checkStage = "wait-for-completion"
        while busy && Date() < end { try await Task.sleep(nanoseconds: 20_000_000) }
        checkStage = "destination"
        guard let target = installed, target == folder.appendingPathComponent("Clips.app", isDirectory: true)
        else { throw InstallIssue.copy }
        checkStage = "success-ui"
        guard
            fields.contains(where: {
                $0.stringValue == InstallerDesign.success
                    && (language != "fa" || $0.baseWritingDirection == .rightToLeft)
            }),
            fields.contains(where: {
                $0.stringValue == (personal ? "~/Applications/Clips.app" : "/Applications/Clips.app")
                    && $0.baseWritingDirection == .leftToRight
            }),
            fields.allSatisfy({ $0.isHidden || $0.frame.width >= $0.intrinsicContentSize.width }),
            let reveal = surface.subviews.compactMap({ $0 as? NSButton }).first(where: {
                $0.title == InstallerDesign.reveal
            }),
            let launch = surface.subviews.compactMap({ $0 as? NSButton }).first(where: {
                $0.title == tr("open.clips")
            }),
            !reveal.isHidden, reveal.isEnabled, reveal.action != nil, surface.bounds.contains(reveal.frame),
            !launch.isHidden, launch.keyEquivalent == "\r", surface.bounds.contains(launch.frame),
            !launch.frame.intersects(reveal.frame), (launch.frame.midX < reveal.frame.midX) == (language == "fa")
        else { throw InstallIssue.copy }
        checkStage = "validation"
        try InstallPayload.validate(target)
        try snapshot(output, name: "installer-done" + suffix)
        checkStage = "duplicate"
        let file = target.appendingPathComponent("Contents/MacOS/Clips")
        let original = try Data(contentsOf: file)
        do {
            _ = try contents.install(in: folder)
            throw InstallIssue.copy
        } catch InstallIssue.occupied {}
        checkStage = "cleanup-duplicate"
        guard try fs.contentsOfDirectory(atPath: folder.path) == ["Clips.app"],
            original == (try Data(contentsOf: file))
        else { throw InstallIssue.copy }
        print(
            "PASS installer", language, action,
            "size, credit, damaged archive, install, signature, duplicate and cleanup")
    }
}
