import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var session: Session
    let pane: SettingsPane
    @LocalState var expandedGeneral = false
    @LocalState private var problem: String?
    @LocalState private var confirmSensitive = false
    @LocalState private var confirmPurge = false
    @LocalState private var confirmTrim = false
    @LocalState private var draftCount: Int?
    @LocalState private var draftBytes: Int?
    @LocalState private var confirmDerived = false
    @LocalState private var removedExclusion: (id: String, name: String)?

    var body: some View {
        Form {
            if session.readOnly {
                recovery
            } else if let problem = session.persistentProblem {
                HStack {
                    note(problem)
                    Spacer()
                    Button(tr("retry")) {
                        if session.policyFailed {
                            session.applyPolicy()
                        } else if session.clearFailed {
                            session.clear(scheduled: true)
                        } else if session.snippetError {
                            session.saveFolders()
                        } else {
                            session.retryCapture()
                        }
                    }
                }
            } else if session.applyingPolicy {
                note(tr("applying.history.settings"))
            }
            if let text = session.message {
                HStack {
                    Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button {
                        session.message = nil
                        session.refreshUI?()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless).accessibilityLabel(tr("dismiss"))
                }
            }
            Group {
                switch pane {
                case .general: general
                case .history: history
                case .menu: menu
                case .types: types
                case .privacy: privacy
                case .shortcuts: shortcuts
                case .about: about
                }
            }.disabled(session.readOnly || session.installing)
        }
        .formStyle(.grouped)
        .disabled(session.transferring)
        .environment(\.locale, Language.locale)
        .environment(\.layoutDirection, Language.rtl ? .rightToLeft : .leftToRight)
        .alert(
            tr("saving.confidential.data"), isPresented: $confirmSensitive
        ) {
            Button(tr("cancel"), role: .cancel) {}
            Button(tr("privacy.save"), role: .destructive) { session.prefs.protect = false }
        } message: {
            Text(
                tr("clips.will.save.marked.passwords.and"))
        }
        .alert(
            tr("deleting.confidential.items"), isPresented: $confirmPurge
        ) {
            Button(tr("cancel"), role: .cancel) {}
            Button(tr("delete.and.enable.protection"), role: .destructive) {
                session.prefs.protect = true
            }
        } message: {
            Text(
                tr("clips.will.remove.marked.items.from"))
        }
        .alert(
            tr("remove.thumbnails.and.recognized.text"),
            isPresented: $confirmDerived
        ) {
            Button(tr("cancel"), role: .cancel) {}
            Button(tr("remove"), role: .destructive) { session.clearDerived() }
        } message: {
            Text(tr("original.items.will.stay.in.history"))
        }
        .alert(tr("reducing.history"), isPresented: $confirmTrim) {
            Button(tr("cancel"), role: .cancel) {
                draftCount = nil
                draftBytes = nil
            }
            Button(tr("reduce"), role: .destructive) {
                if let n = draftCount { session.prefs.maxItems = n }
                if let n = draftBytes { session.prefs.maxSize = n }
                draftCount = nil
                draftBytes = nil
            }
        } message: {
            Text(tr("items.beyond.the.new.limit.will"))
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    @ViewBuilder private var recovery: some View {
        Section(tr("recovery")) {
            note(
                tr("recording.and.cleanup.are.paused.your"))
            if session.badRecords > 0 || session.badFolders {
                note(
                    tr("unreadable.history.items", session.badRecords)
                )
                if session.badFolders { note(tr("couldn.t.read.snippets")) }
            }
            note(
                tr("the.copy.uses.the.same.keychain"))
            Button(tr("save.encrypted.copy")) { session.exportRecovered() }
            if session.recoveringPreferences {
                note(
                    tr("damaged.preferences.were.set.aside.recording"))
                Button(tr("reset.preferences")) { session.restorePreferences() }
            }
        }
    }
    private var pasteInstructions: String {
        if #available(macOS 27.3, *) {
            if !session.needsAccessibility {
                return tr("apps.for.automatic.paste")
            }
            return tr("click.and.add.clips.choose.individual")
        }
        return tr("allow.clips.to.control.apps.for")
    }
    @ViewBuilder private var general: some View {
        if session.denied {
            Section {
                Label(tr("permission.clipboard.denied"), systemImage: "lock")
                note(
                    tr("in.privacy.security.open.paste.from"))
                Button(tr("clipboard.access.settings")) {
                    session.clipboardSettings()
                }
            }
        }
        Section {
            Toggle(
                tr("open.at.login"),
                isOn: Binding(get: { session.loginEnabled }, set: { session.setLogin($0) }))
            Toggle(
                tr("paste.automatically.after.selection"),
                isOn: $session.prefs.automatic
            )
            if session.showsPasteSettings {
                HStack {
                    note(pasteInstructions)
                    Spacer()
                    Button(tr("set.up.automatic.paste")) {
                        session.accessibilitySettings()
                    }
                    .fixedSize()
                }
            }
            Toggle(
                tr("show.search.in.shortcut.menus"),
                isOn: $session.prefs.useSearch)
        }
        Section(tr("appearance")) {
            Picker(tr("theme"), selection: $session.prefs.theme) {
                Text(tr("system")).tag(Theme.system)
                Text(tr("light")).tag(Theme.light)
                Text(tr("dark")).tag(Theme.dark)
            }
            Picker(tr("language"), selection: $session.prefs.language) {
                ForEach(Language.allCases, id: \.self) { language in Text(language.name).tag(language) }
            }
            Picker(tr("menu.bar.icon"), selection: $session.prefs.icon) {
                Label(tr("outline"), systemImage: "doc.on.clipboard").tag(BarStyle.normal)
                Label(tr("filled"), systemImage: "doc.on.clipboard.fill").tag(BarStyle.filled)
                Text(tr("hidden")).tag(BarStyle.hidden)
                    .disabled(!session.demo && session.hotKeys?.isActive("settings") != true)
            }
        }
        Section {
            if let main = session.prefs.shortcuts["main"] {
                LabeledContent(tr("open.history.and.snippets")) {
                    if session.keyErrors["main"] != nil {
                        Button(tr("inactive")) { session.command?("keySettings") }
                    }
                    Text(main.label).monospacedDigit().foregroundStyle(
                        session.keyErrors["main"] == nil ? Color.primary : Color.secondary)
                }
            }
            if session.prefs.icon == .hidden {
                LabeledContent(tr("open.settings")) {
                    Text(session.prefs.shortcuts["settings"]?.label ?? "⌃⌥⇧⌘V").monospacedDigit()
                }
            }
            LabeledContent(tr("import.from.clipy")) {
                if session.transferring && !session.archiveBusy { ProgressView().controlSize(.small) }
                Button(tr("choose.database")) { session.chooseClipyDatabase() }
                    .disabled(session.transferring || session.readOnly)
            }
            if let message = session.transferMessage { note(message) }
            LabeledContent(tr("recording")) {
                Button(
                    session.recordingPaused ? tr("recording.resume") : tr("pause")
                ) {
                    session.togglePause()
                }
            }
            DisclosureGroup(tr("text.display"), isExpanded: $expandedGeneral) {
                VStack(alignment: .leading, spacing: 6) {
                    destinationRules
                    Divider().padding(.vertical, 4)
                    Text(tr("archive.title")).font(.headline)
                    note(session.memoryOnly ? tr("archive.memory") : tr("archive.hint"))
                    HStack {
                        if session.archiveBusy { ProgressView().controlSize(.small) }
                        Button(tr("archive.export")) { session.transferArchive(export: true) }
                        Button(tr("archive.import")) { session.transferArchive(export: false) }
                    }.disabled(session.transferring || session.readOnly)
                    if let message = session.archiveMessage { note(message) }
                }.padding(.leading, 11).padding(.vertical, 6)
            }
        }
    }

    @ViewBuilder private var history: some View {
        Section {
            Quantity(
                label: tr("item.limit"),
                value: Binding(
                    get: { draftCount ?? session.prefs.maxItems },
                    set: { n in
                        let value = min(1000, max(1, session.pinnedCount, n))
                        if value < session.history.count {
                            draftCount = value
                            confirmTrim = true
                        } else {
                            session.prefs.maxItems = value
                        }
                    }), limits: max(1, session.pinnedCount)...1000)
            Quantity(
                label: tr("history.size"),
                value: Binding(
                    get: { draftBytes ?? session.prefs.maxSize },
                    set: { n in
                        let value = min(4096, max(minimumHistorySize, n))
                        if value * mebibyte < session.storageBytes {
                            draftBytes = value
                            confirmTrim = true
                        } else {
                            session.prefs.maxSize = value
                        }
                    }), limits: minimumHistorySize...4096, unit: tr("mib"))
            Quantity(
                label: tr("per.item"), value: $session.prefs.itemSize,
                limits: 1...min(128, session.prefs.maxSize), unit: tr("mib"))
            Picker(tr("sort.by"), selection: $session.prefs.sort) {
                Text(tr("last.used")).tag(Position.used)
                Text(tr("date.created")).tag(Position.created)
            }
            Picker(tr("when.copying.again"), selection: $session.prefs.duplicates) {
                Text(tr("update.previous.item")).tag(DuplicateRule.update)
                Text(tr("keep.both")).tag(DuplicateRule.keep)
                Text(tr("skip.duplicate")).tag(DuplicateRule.ignore)
            }
            Toggle(
                tr("add.selected.snippets.to.history"),
                isOn: $session.prefs.rememberSnippets)
            Toggle(
                tr("history.economy"),
                isOn: Binding(
                    get: { session.prefs.economicalPolling == true },
                    set: { session.prefs.economicalPolling = $0 ? true : nil })
            )
            .help(tr("history.economy.detail"))
            if session.prefs.economicalPolling == true { note(tr("history.economy.detail")) }
        }
        Section {
            Toggle(tr("clear.on.quit"), isOn: $session.prefs.clearOnQuit)
            Picker(tr("history.cleanup.schedule"), selection: $session.prefs.clearEvery) {
                Text(tr("manually")).tag(0)
                Text(tr("every.5.minutes")).tag(300)
                Text(tr("every.30.minutes")).tag(1800)
                Text(tr("every.hour")).tag(3600)
                Text(tr("every.4.hours")).tag(14400)
                Text(tr("every.8.hours")).tag(28800)
                Text(tr("every.day")).tag(86400)
                Text(tr("every.3.days")).tag(259200)
                Text(tr("every.week")).tag(604800)
            }
            Toggle(
                tr("confirm.manual.clearing"),
                isOn: $session.prefs.confirmClear)
            HStack {
                note(
                    tr("of", session.history.count, session.prefs.maxItems))
                note(
                    (Double(session.storageBytes) / Double(mebibyte)).formatted(
                        .number.precision(.fractionLength(2)).locale(Language.locale)) + " " + tr("mib"))
                Spacer()
                Button(tr("action.clear.history")) { session.command?("clear") }.disabled(
                    session.history.isEmpty)
            }
        } footer: {
            note(
                tr("per.item.counts.all.formats.total"))
        }
    }

    private var minimumHistorySize: Int { min(4096, max(8, (session.pinnedBytes + mebibyte - 1) / mebibyte)) }

    @ViewBuilder private var menu: some View {
        Section(tr("standard.menu")) {
            Quantity(
                label: tr("items.at.top.level"), value: $session.prefs.inlineCount,
                limits: 0...100)
            Quantity(
                label: tr("history.items.per.group"),
                value: $session.prefs.folderSize,
                limits: 1...100)
            note(
                tr("at.top.per.group", session.prefs.inlineCount, session.prefs.folderSize))
        }
        Section(tr("menu.and.search")) {
            Quantity(
                label: tr("title.length"), value: $session.prefs.titleLength, limits: 1...1000)
            Toggle(
                tr("snippets.above.history"), isOn: $session.prefs.snippetsFirst)
            Toggle(tr("select.first.item"), isOn: $session.prefs.firstSelected)
            Toggle(tr("show.clear.history"), isOn: $session.prefs.clearMenu)
        }
        Section(tr("items")) {
            Toggle(tr("icons"), isOn: $session.prefs.icons)
            if session.prefs.icons {
                Quantity(
                    label: tr("menu.icon.size"), value: $session.prefs.menuIconSize,
                    limits: 12...32, unit: "pt")
            }
            Toggle(tr("numbers"), isOn: $session.prefs.numbers)
            Toggle(tr("start.at.zero"), isOn: $session.prefs.startZero).disabled(
                !session.prefs.numbers)
            Toggle(tr("select.with.number.keys"), isOn: $session.prefs.numericShortcuts)
                .disabled(!session.prefs.numbers)
            Toggle(tr("show.tooltips"), isOn: $session.prefs.tooltips)
            if session.prefs.tooltips {
                Quantity(
                    label: tr("tooltip.length"), value: $session.prefs.tipLength,
                    limits: 1...10000)
            }
        }
        Section(tr("previews")) {
            DisclosureGroup(tr("text.display")) {
                HStack {
                    Stepper(
                        tr("text.scale", 13 + session.prefs.fontStep),
                        value: Binding(get: { session.prefs.fontStep }, set: { session.prefs.panelScale = $0 }),
                        in: -2...6)
                    Button(tr("reset") + "  ⌘0") { session.prefs.panelScale = nil }
                }
                Toggle(
                    tr("text.mono"),
                    isOn: Binding(
                        get: { session.prefs.monoPreview == true }, set: { session.prefs.monoPreview = $0 }))
                Toggle(
                    tr("text.syntax"),
                    isOn: Binding(
                        get: { session.prefs.syntaxColors != false }, set: { session.prefs.syntaxColors = $0 }))
                Toggle(
                    tr("clean.title"),
                    isOn: Binding(
                        get: { session.prefs.quickActions != false }, set: { session.prefs.quickActions = $0 }))
                note(tr("text.shortcuts"))
            }
            Toggle(tr("show.thumbnails"), isOn: $session.prefs.thumbnails)
            if session.prefs.thumbnails {
                Quantity(
                    label: tr("width"), value: $session.prefs.thumbWidth, limits: 1...512, unit: "pt")
                Quantity(
                    label: tr("height"), value: $session.prefs.thumbHeight, limits: 1...512, unit: "pt"
                )
            }
            note(
                tr("search.shows.up.to.9.rows"))
            Toggle(tr("color.swatches"), isOn: $session.prefs.colors)
            if session.prefs.colors {
                Toggle(tr("allow.hex.without"), isOn: $session.prefs.bareHex)
                Toggle(tr("css.color.names"), isOn: $session.prefs.cssNames)
            }
        }
    }
}

extension SettingsView {
    @ViewBuilder fileprivate var types: some View {
        Section(tr("save.to.history")) {
            ForEach(Kind.allCases, id: \.self) { kind in
                Toggle(
                    isOn: Binding(
                        get: { session.prefs.enabled.contains(kind) },
                        set: { value in
                            var next = session.prefs
                            if value {
                                next.enabled.insert(kind)
                            } else {
                                next.enabled.remove(kind)
                                if kind == .image { next.screenshots = false }
                            }
                            session.prefs = next
                        })
                ) { Label(kind.name, systemImage: kind.symbol) }
            }
        }
        Section {
            Toggle(tr("save.screenshots"), isOn: $session.prefs.screenshots)
            if session.prefs.screenshots {
                note(
                    tr("saved.screenshots.have.no.reliable.source"))
                Toggle(
                    tr("skip.screenshots.with.an.unknown.source"),
                    isOn: Binding(
                        get: { session.prefs.skipUnattributedScreenshots == true },
                        set: { session.prefs.skipUnattributedScreenshots = $0 }))
                if session.recordingUnavailable {
                    note(
                        tr("couldn.t.start.watching.for.screenshots"))
                }
            }
            Toggle(
                tr("recognize.text.in.images"), isOn: $session.prefs.ocr)
        } footer: {
            note(
                tr("clips.processes.up.to.8.images"))
        }.disabled(!session.prefs.enabled.contains(.image))
        Section {
            Button(tr("media.remove.derived")) {
                confirmDerived = true
            }
        }
    }

    @ViewBuilder fileprivate var privacy: some View {
        Section {
            Toggle(
                tr("memory.title"),
                isOn: Binding(
                    get: { session.memoryOnly }, set: { session.confirmMemoryMode($0) })
            )
            .disabled(session.readOnly || session.transferring || session.applyingPolicy)
            if session.memoryOnly { note(tr("memory.active")) }
            Toggle(
                tr("skip.confidential.content"),
                isOn: Binding(
                    get: { session.prefs.protect },
                    set: { value in
                        if !value {
                            confirmSensitive = true
                        } else if session.history.contains(where: \.hidden) {
                            confirmPurge = true
                        } else {
                            session.prefs.protect = true
                        }
                    }))
            Toggle(
                tr("skip.universal.clipboard"),
                isOn: $session.prefs.excludeRemote)
            Toggle(
                tr("keep.copies.from.clips.on.this"),
                isOn: Binding(get: { session.prefs.localOnly == true }, set: { session.prefs.localOnly = $0 }))
        } footer: {
            note(
                tr("pause.recording.before.copying.passwords.because"))
        }
        Section {
            ForEach(
                session.prefs.excluded.keys.sorted {
                    (session.prefs.excluded[$0] ?? $0).localizedStandardCompare(session.prefs.excluded[$1] ?? $1)
                        == .orderedAscending
                }, id: \.self
            ) { id in
                HStack {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(
                            width: 22, height: 22)
                    } else {
                        Text(String((session.prefs.excluded[id] ?? id).prefix(1)).uppercased()).font(
                            .callout.weight(.medium)
                        ).frame(width: 22, height: 22).background(.quaternary, in: Circle())
                    }
                    let name = session.prefs.excluded[id] ?? id
                    Text(name).help(id).accessibilityLabel(tr("is.excluded", name))
                    Spacer()
                    Button {
                        removedExclusion = (id, name)
                        session.prefs.excluded.removeValue(forKey: id)
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless).accessibilityLabel(
                        tr("remove.from.exclusions", name))
                }
            }
            Button {
                addApplications()
            } label: {
                Label(tr("add.app"), systemImage: "plus")
            }
            .buttonStyle(.borderless)
            if let removed = removedExclusion, session.prefs.excluded[removed.id] == nil {
                Button(tr("exclude.again", removed.name)) {
                    session.prefs.excluded[removed.id] = removed.name
                    removedExclusion = nil
                }
            }
            if !Set(Preferences().excluded.keys).isSubset(of: Set(session.prefs.excluded.keys)) {
                Button(tr("restore.default.exclusions")) {
                    session.prefs.excluded.merge(Preferences().excluded) { current, _ in current }
                }
            }
        } header: {
            Text(tr("recording.is.off.for.these.apps"))
        } footer: {
            note(
                tr("clips.checks.the.source.and.the"))
        }
    }

    private var destinationRules: some View {
        Group {
            Text(tr("rule.title")).font(.headline)
            note(tr("rule.hint"))
            ForEach((session.prefs.destinations ?? [:]).keys.sorted(), id: \.self) { id in
                if let rule = session.prefs.destinations?[id] {
                    HStack {
                        Toggle(
                            rule.name,
                            isOn: Binding(
                                get: { session.prefs.destinations?[id]?.enabled ?? false },
                                set: { session.prefs.destinations?[id]?.enabled = $0 }
                            )
                        ).lineLimit(1).help(id)
                        Spacer()
                        Picker(
                            rule.name,
                            selection: Binding(
                                get: { session.prefs.destinations?[id]?.style ?? .standard },
                                set: { session.prefs.destinations?[id]?.style = $0 })
                        ) {
                            ForEach(PasteStyle.allCases, id: \.self) { style in Text(style.title).tag(style) }
                        }.labelsHidden().disabled(!rule.enabled)
                        Button {
                            session.prefs.destinations?.removeValue(forKey: id)
                        } label: {
                            Image(systemName: "minus.circle")
                        }.buttonStyle(.borderless).accessibilityLabel(tr("delete") + " " + rule.name)
                    }
                }
            }
            Button(tr("rule.add")) { addApplications(destination: true) }
        }
    }

    fileprivate func addApplications(destination: Bool = false) {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.applicationBundle]
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = true
        picker.directoryURL = URL(fileURLWithPath: "/Applications")
        picker.prompt = tr("add")
        guard picker.runModal() == .OK else { return }
        var values = session.prefs.excluded
        var rules = session.prefs.destinations ?? [:]
        for url in picker.urls {
            if let id = Bundle(url: url)?.bundleIdentifier {
                let name = url.deletingPathExtension().lastPathComponent
                if destination {
                    rules[id] = rules[id] ?? PasteRule(name: name)
                } else {
                    values[id] = name
                }
            }
        }
        if destination { session.prefs.destinations = rules } else { session.prefs.excluded = values }
    }

    @ViewBuilder fileprivate var shortcuts: some View {
        if !session.keyErrors.isEmpty {
            Section(tr("inactive.shortcuts")) {
                ForEach(session.keyErrors.keys.sorted(), id: \.self) { id in
                    if let folder = session.folders.first(where: { $0.hotKeyID == id }) {
                        Button(folder.displayName) { session.command?("edit." + folder.id.uuidString) }
                    } else if let folder = session.folders.first(where: {
                        $0.snippets.contains(where: { $0.hotKeyID == id })
                    }),
                        let item = folder.snippets.first(where: { $0.hotKeyID == id })
                    {
                        Button(folder.displayName + " · " + item.name) {
                            session.command?("editSnippet." + item.id.uuidString)
                        }
                    } else if let action = KeyChord.actions.first(where: { $0.0 == id }) {
                        Text(action.1)
                    }
                }
                Button(tr("retry.registration")) { session.registerShortcuts() }
            }
        }
        Section {
            ForEach(KeyChord.actions, id: \.0) { action in
                HStack {
                    Text(action.1)
                    Spacer()
                    ShortcutControl(session: session, id: action.0, label: action.1)
                }
                .accessibilityElement(children: .contain)
            }
        } header: {
            Text(tr("global.shortcuts"))
        } footer: {
            note(
                tr("use.or.with.another.key.press") + " " + tr("cycle.hint"))
        }
        Section {
            ForEach(Verb.allCases, id: \.self) { verb in
                Picker(
                    verb.name,
                    selection: Binding(
                        get: { session.prefs.modifier(for: verb) },
                        set: { value in
                            do {
                                var next = session.prefs
                                try next.setModifier(value, for: verb)
                                session.prefs = next
                                problem = nil
                            } catch { problem = error.localizedDescription }
                        })
                ) {
                    ForEach(KeyMod.allCases, id: \.self) { key in
                        Text(key.name).tag(key).disabled(
                            key != .none
                                && Verb.allCases.contains(where: {
                                    $0 != verb && session.prefs.modifier(for: $0) == key
                                }))
                    }
                }
            }
            if let problem { Text(problem).foregroundStyle(.red) }
        } header: {
            Text(tr("while.selecting.an.item"))
        } footer: {
            note(
                tr("hold.the.assigned.key.while.clicking"))
        }
    }

    static func aboutVersion(_ info: [String: Any]?) -> (label: String, copy: String) {
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        guard let build = info?["CFBundleVersion"] as? String, !build.isEmpty else { return (version, version) }
        return (version, "\(version) (\(build))")
    }

    @ViewBuilder fileprivate var about: some View {
        let version = Self.aboutVersion(Bundle.main.infoDictionary)
        Section {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Clips").font(.title2).fontWeight(.semibold)
                    Text(tr("version") + version.label).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                Button {
                    session.copyVersion(version.copy)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help(tr("copy.version"))
                .accessibilityLabel(tr("copy.version"))
            }
        } footer: {
            note(
                tr("history.and.snippets.are.encrypted.on"))
        }
        Section(tr("updates")) {
            UpdateControls(updater: session.updater)
        }
        DisclosureGroup(tr("local.folder.checks")) {
            LabeledContent(tr("releases.folder")) {
                if let url = session.prefs.updateDirectory {
                    Text(url.lastPathComponent).lineLimit(1).help(url.path)
                    Button {
                        session.prefs.updateDirectory = nil
                        session.prefs.checkEvery = 0
                        session.prefs.lastChecked = nil
                        session.updateSummary = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }.buttonStyle(.borderless).accessibilityLabel(tr("clear.directory"))
                }
                Button(tr("choose")) { session.command?("updateFolder") }
            }
            Picker(tr("check.for.updates"), selection: $session.prefs.checkEvery) {
                Text(tr("manually")).tag(0)
                ForEach(AppUpdater.Interval.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
            }.disabled(session.prefs.updateDirectory == nil)
            HStack {
                if session.checkingUpdate { ProgressView().controlSize(.small) }
                if let status = session.updateSummary {
                    note(status)
                } else if let date = session.prefs.lastChecked {
                    Text(date, style: .date).foregroundStyle(.secondary)
                }
                Spacer()
                Button(tr("check.folder")) { session.command?("manualUpdate") }
                    .disabled(session.checkingUpdate)
            }
            note(
                tr("clips.shows.newer.versions.from.this"))
        }
    }
}

private struct UpdateControls: View {
    @ObservedObject var updater: AppUpdater

    var body: some View {
        Toggle(
            tr("install.updates.automatically"),
            isOn: Binding(get: { updater.automatic }, set: { updater.setAutomatic($0) })
        )
        .toggleStyle(.checkbox)
        .disabled(updater.isInstalling || (updater.status.busy && !updater.automatic))
        .help(tr("updates.automatic.help"))
        if updater.automatic {
            Picker(
                tr("check.for.updates"), selection: Binding(get: { updater.interval }, set: { updater.setInterval($0) })
            ) {
                ForEach(AppUpdater.Interval.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .disabled(updater.isInstalling)
        }
        HStack(spacing: 8) {
            if updater.status.busy { ProgressView().controlSize(.small) }
            VStack(alignment: .leading, spacing: 3) {
                Text(updater.status.detail).font(.callout)
                if let date = updater.lastSuccessfulCheck {
                    let style = Date.FormatStyle(date: .numeric, time: .shortened, locale: Language.locale)
                    Text(tr("updates.last.success", date.formatted(style))).font(.caption)
                }
            }
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(tr("update.check.now")) { updater.check() }
                .disabled(updater.status.busy)
            if case .ready = updater.status {
                Button(tr("later")) { updater.later() }
            }
            if case .available = updater.status {
                Button(tr("install.and.restart")) { updater.download() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}
