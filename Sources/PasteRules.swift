import AppKit

enum PasteStyle: String, Codable, CaseIterable {
    case standard, plain, original, copy
    var title: String {
        switch self {
        case .standard: return tr("rule.default")
        case .plain: return tr("rule.plain")
        case .original: return tr("rule.original")
        case .copy: return tr("rule.copy")
        }
    }
}

struct PasteRule: Equatable, Codable {
    let name: String
    var style: PasteStyle = .standard
    var enabled = true
}

extension Preferences {
    func style(for bundle: String?) -> PasteStyle {
        guard let bundle, let rule = destinations?[bundle], rule.enabled else { return .standard }
        return rule.style
    }
}

/// Keep format selection separate from authorization. The only possible change
/// to automatic paste here is to turn it off for this invocation.
struct PastePlan: Equatable {
    let bundle: String?
    let configured: PasteStyle
    let choice: PasteStyle?
    let copyOnly: Bool
    var plain: Bool { (choice ?? configured) == .plain }
    var manual: Bool { copyOnly || (choice ?? configured) == .copy }
}

extension Session {
    func destination(_ pid: pid_t?) -> String? {
        if demo { return demoDestination }
        guard let pid, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return nil }
        return app.bundleIdentifier
    }

    func pastePlan(_ pid: pid_t?, choice: PasteStyle? = nil, copyOnly: Bool = false) -> PastePlan {
        let bundle = destination(pid)
        return PastePlan(
            bundle: bundle, configured: prefs.style(for: bundle), choice: choice ?? (copyOnly ? .copy : nil),
            copyOnly: copyOnly)
    }
}
