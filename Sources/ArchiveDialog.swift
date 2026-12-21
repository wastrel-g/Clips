import AppKit

/// All prompts are local. Names, clipboard contents and snippet text never appear
/// in the confirmation, in an error or in the file name suggested to the user.
@MainActor
enum ArchiveDialog {
    private static func layout(_ alert: NSAlert, _ views: [NSView]) {
        let stack = NSStackView(views: views)
        stack.userInterfaceLayoutDirection = Language.rtl ? .rightToLeft : .leftToRight
        for view in views { view.userInterfaceLayoutDirection = stack.userInterfaceLayoutDirection }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        stack.frame.size = stack.fittingSize
        alert.accessoryView = stack
    }
    private static func cancel(_ alert: NSAlert) {
        alert.addButton(withTitle: tr("cancel")).keyEquivalent = "\u{1B}"
    }

    static func credentials(export: Bool, allowed: Set<ArchivePart>) throws -> (String, Set<ArchivePart>)? {
        let alert = NSAlert()
        alert.messageText = export ? tr("archive.export") : tr("archive.import")
        let password = NSSecureTextField()
        let repeatField = NSSecureTextField()
        defer {
            password.stringValue = ""
            repeatField.stringValue = ""
        }
        let fields = export ? [password, repeatField] : [password]
        for field in fields {
            field.placeholderString = field === password ? tr("archive.password") : tr("archive.repeat")
            field.setAccessibilityLabel(field.placeholderString)
            field.widthAnchor.constraint(equalToConstant: 316).isActive = true
        }
        let options = export ? selectors(allowed: allowed) : []
        layout(alert, options.map(\.1) + fields)
        alert.window.initialFirstResponder = password
        alert.informativeText = export ? tr("archive.exportHint") : tr("archive.openHint")
        alert.addButton(withTitle: export ? tr("archive.export") : tr("archive.inspect"))
        cancel(alert)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        guard password.stringValue.count >= 10, password.stringValue.utf8.count <= 1024 else {
            throw Issue.xml(tr("archive.passwordLength"))
        }
        guard !export || password.stringValue == repeatField.stringValue else {
            throw Issue.xml(tr("archive.mismatch"))
        }
        let selected = Set(options.filter { $0.1.state == .on }.map(\.0))
        guard !export || !selected.isEmpty else { throw Issue.noSelection }
        return (password.stringValue, selected)
    }

    private static func selectors(
        allowed: Set<ArchivePart>, counts: [ArchivePart: Int]? = nil
    ) -> [(ArchivePart, NSButton)] {
        ArchivePart.allCases.filter { allowed.contains($0) }.map { part in
            var title = part.title
            if let counts { title += "  ·  \(counts[part] ?? 0)" }
            let option = NSButton(checkboxWithTitle: title, target: nil, action: nil)
            option.state = ArchivePart.recommended.contains(part) ? .on : .off
            return (part, option)
        }
    }

    static func confirm(parts: Set<ArchivePart>, stats: PortableArchive.Stats) throws -> ArchiveChoice? {
        guard !parts.isEmpty else { throw Issue.privacy }
        let alert = NSAlert()
        alert.messageText = tr("archive.import")
        alert.informativeText =
            tr("archive.summary", stats.duplicates, stats.conflicts, stats.unmatched) + "\n" + tr("archive.mergeHint")
        let options = selectors(allowed: parts, counts: stats.counts)
        let trust = NSButton(checkboxWithTitle: tr("archive.trust"), target: nil, action: nil)
        trust.state = .off
        let canTrust = !parts.isDisjoint(with: [.settings, .snippets])
        layout(alert, options.map(\.1) + (canTrust ? [trust] : []))
        alert.addButton(withTitle: tr("archive.merge"))
        alert.addButton(withTitle: tr("archive.replace")).hasDestructiveAction = true
        cancel(alert)
        let response = alert.runModal()
        guard response == .alertFirstButtonReturn || response == .alertSecondButtonReturn else { return nil }
        let selected = Set(options.filter { $0.1.state == .on }.map(\.0))
        guard !selected.isEmpty else { throw Issue.noSelection }
        let replace = response == .alertSecondButtonReturn
        if replace {
            let warning = NSAlert()
            warning.messageText = tr("archive.replace")
            let list = options.filter { selected.contains($0.0) }.map { $0.0.title }.joined(separator: ", ")
            warning.informativeText = tr("archive.replaceHint", list)
            warning.alertStyle = .warning
            warning.addButton(withTitle: tr("archive.replace")).hasDestructiveAction = true
            cancel(warning)
            guard warning.runModal() == .alertFirstButtonReturn else { return nil }
        }
        return ArchiveChoice(parts: selected, replace: replace, trusted: trust.state == .on)
    }
}
