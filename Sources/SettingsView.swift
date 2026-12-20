import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var session: Session
    let pane: SettingsPane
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
                    Button(localized("Повторить", "Retry")) {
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
                note(localized("Применение настроек истории", "Applying history settings"))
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
                    .buttonStyle(.borderless).accessibilityLabel(localized("Закрыть сообщение", "Dismiss"))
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
        .environment(\.locale, Locale(identifier: Language.russian ? "ru_RU" : "en_US"))
        .alert(
            localized("Сохранение конфиденциальных данных", "Saving confidential data"), isPresented: $confirmSensitive
        ) {
            Button(localized("Отмена", "Cancel"), role: .cancel) {}
            Button(localized("Сохранять", "Save"), role: .destructive) { session.prefs.protect = false }
        } message: {
            Text(
                localized(
                    "Clips будет сохранять помеченные пароли и коды, скрывая их содержимое в меню",
                    "Clips will save marked passwords and codes and hide their contents in menus"))
        }
        .alert(
            localized("Удаление конфиденциальных записей", "Deleting confidential items"), isPresented: $confirmPurge
        ) {
            Button(localized("Отмена", "Cancel"), role: .cancel) {}
            Button(localized("Удалить и включить защиту", "Delete and enable protection"), role: .destructive) {
                session.prefs.protect = true
            }
        } message: {
            Text(
                localized(
                    "Clips удалит помеченные записи из истории и сохранит текущий буфер",
                    "Clips will remove marked items from history and keep the current clipboard"))
        }
        .alert(
            localized("Удалить миниатюры и распознанный текст?", "Remove thumbnails and recognized text?"),
            isPresented: $confirmDerived
        ) {
            Button(localized("Отмена", "Cancel"), role: .cancel) {}
            Button(localized("Удалить", "Remove"), role: .destructive) { session.clearDerived() }
        } message: {
            Text(localized("Исходные записи останутся в истории", "Original items will stay in history."))
        }
        .alert(localized("Сокращение истории", "Reducing history"), isPresented: $confirmTrim) {
            Button(localized("Отмена", "Cancel"), role: .cancel) {
                draftCount = nil
                draftBytes = nil
            }
            Button(localized("Сократить", "Reduce"), role: .destructive) {
                if let n = draftCount { session.prefs.maxItems = n }
                if let n = draftBytes { session.prefs.maxSize = n }
                draftCount = nil
                draftBytes = nil
            }
        } message: {
            Text(localized("Записи сверх нового лимита будут удалены", "Items beyond the new limit will be deleted"))
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    @ViewBuilder private var recovery: some View {
        Section(localized("Восстановление", "Recovery")) {
            note(
                localized(
                    "Запись и очистка остановлены. Библиотека открыта только для чтения.",
                    "Recording and cleanup are paused. Your library is read-only."))
            if session.badRecords > 0 || session.badFolders {
                note(
                    localized(
                        "Пропущено записей   \(session.badRecords)", "Unreadable history items   \(session.badRecords)")
                )
                if session.badFolders { note(localized("Шаблоны не удалось прочитать", "Couldn’t read snippets")) }
            }
            note(
                localized(
                    "Копия сохранит читаемые данные с текущим ключом в Связке ключей.",
                    "The copy uses the same Keychain key and includes only readable data."))
            Button(localized("Сохранить зашифрованную копию", "Save encrypted copy")) { session.exportRecovered() }
            if session.recoveringPreferences {
                note(
                    localized(
                        "Повреждённые настройки сохранены отдельно. После сброса запись останется на паузе.",
                        "Damaged preferences were set aside. Recording will stay paused after reset."))
                Button(localized("Сбросить настройки", "Reset preferences")) { session.restorePreferences() }
            }
        }
    }
    private var pasteInstructions: String {
        if #available(macOS 27.3, *) {
            if !session.needsAccessibility {
                return localized("Приложения для автовставки", "Apps for automatic paste")
            }
            return localized(
                "Добавьте Clips через «+» и выберите нужные приложения. Полный доступ к Mac не требуется. Для ручной вставки нажмите ⌘V",
                "Click + and add Clips. Choose individual apps. Full control of your Mac is unnecessary. Press ⌘V to paste manually."
            )
        }
        return localized(
            "Разрешите Clips управлять приложениями\nДля ручной вставки нажмите ⌘V",
            "Allow Clips to control apps for automatic paste\nPress ⌘V to paste manually")
    }
    @ViewBuilder private var general: some View {
        if session.denied {
            Section {
                Label(localized("Доступ к буферу обмена запрещён", "Clipboard access denied"), systemImage: "lock")
                note(
                    localized(
                        "Откройте «Конфиденциальность и безопасность», затем «Вставка из других приложений». Разрешите чтение для Clips.",
                        "In Privacy & Security, open Paste from Other Apps and allow Clips."))
                Button(localized("Настроить чтение буфера", "Clipboard access settings")) {
                    session.clipboardSettings()
                }
            }
        }
        Section {
            Toggle(
                localized("Открывать при входе в систему", "Open at login"),
                isOn: Binding(get: { session.loginEnabled }, set: { session.setLogin($0) }))
            Toggle(
                localized("Вставлять сразу после выбора", "Paste automatically after selection"),
                isOn: $session.prefs.automatic
            )
            if session.showsPasteSettings {
                HStack {
                    note(pasteInstructions)
                    Spacer()
                    Button(localized("Настроить автовставку", "Set up automatic paste")) {
                        session.accessibilitySettings()
                    }
                    .fixedSize()
                }
            }
            Toggle(
                localized("Открывать поиск по сочетаниям клавиш", "Show search in shortcut menus"),
                isOn: $session.prefs.useSearch)
        }
        Section(localized("Оформление", "Appearance")) {
            Picker(localized("Тема", "Appearance"), selection: $session.prefs.theme) {
                Text(localized("Системная", "System")).tag(Theme.system)
                Text(localized("Светлая", "Light")).tag(Theme.light)
                Text(localized("Тёмная", "Dark")).tag(Theme.dark)
            }
            Picker(localized("Язык", "Language"), selection: $session.prefs.language) {
                Text(localized("Как в системе", "System")).tag(Language.automatic)
                Text("Русский").tag(Language.ru)
                Text("English").tag(Language.en)
            }
            Picker(localized("Значок в строке меню", "Menu bar icon"), selection: $session.prefs.icon) {
                Label(localized("Контур", "Outline"), systemImage: "doc.on.clipboard").tag(BarStyle.normal)
                Label(localized("С заливкой", "Filled"), systemImage: "doc.on.clipboard.fill").tag(BarStyle.filled)
                Text(localized("Скрыть", "Hidden")).tag(BarStyle.hidden)
                    .disabled(!session.demo && session.hotKeys?.isActive("settings") != true)
            }
        }
        Section {
            if let main = session.prefs.shortcuts["main"] {
                LabeledContent(localized("Открыть историю и шаблоны", "Open history and snippets")) {
                    if session.keyErrors["main"] != nil {
                        Button(localized("Неактивно", "Inactive")) { session.command?("keySettings") }
                    }
                    Text(main.label).monospacedDigit().foregroundStyle(
                        session.keyErrors["main"] == nil ? Color.primary : Color.secondary)
                }
            }
            if session.prefs.icon == .hidden {
                LabeledContent(localized("Открыть настройки", "Open settings")) {
                    Text(session.prefs.shortcuts["settings"]?.label ?? "⌃⌥⇧⌘V").monospacedDigit()
                }
            }
            LabeledContent(localized("Перенос из Clipy", "Import from Clipy")) {
                if session.transferring { ProgressView().controlSize(.small) }
                Button(localized("Выбрать базу", "Choose database")) { session.chooseClipyDatabase() }
            }
            if let message = session.transferMessage { note(message) }
            LabeledContent(localized("Запись истории", "Recording")) {
                Button(
                    session.recordingPaused ? localized("Продолжить", "Resume") : localized("Приостановить", "Pause")
                ) {
                    session.togglePause()
                }
            }
        }
    }

    @ViewBuilder private var history: some View {
        Section {
            Quantity(
                label: localized("Число записей", "Item limit"),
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
                label: localized("Общий размер истории", "History size"),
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
                    }), limits: minimumHistorySize...4096, unit: localized("МиБ", "MiB"))
            Quantity(
                label: localized("Одна запись", "Per item"), value: $session.prefs.itemSize,
                limits: 1...min(128, session.prefs.maxSize), unit: localized("МиБ", "MiB"))
            Picker(localized("Сортировка", "Sort by"), selection: $session.prefs.sort) {
                Text(localized("По последнему использованию", "Last used")).tag(Position.used)
                Text(localized("По времени создания", "Date created")).tag(Position.created)
            }
            Picker(localized("Повторное копирование", "When copying again"), selection: $session.prefs.duplicates) {
                Text(localized("Обновить запись", "Update previous item")).tag(DuplicateRule.update)
                Text(localized("Сохранить обе записи", "Keep both")).tag(DuplicateRule.keep)
                Text(localized("Пропустить повтор", "Skip duplicate")).tag(DuplicateRule.ignore)
            }
            Toggle(
                localized("Добавлять выбранные шаблоны в историю", "Add selected snippets to history"),
                isOn: $session.prefs.rememberSnippets)
        }
        Section {
            Toggle(localized("Очищать при выходе из Clips", "Clear on quit"), isOn: $session.prefs.clearOnQuit)
            Picker(localized("Очистка истории", "Clear history"), selection: $session.prefs.clearEvery) {
                Text(localized("Вручную", "Manually")).tag(0)
                Text(localized("Каждые 5 минут", "Every 5 minutes")).tag(300)
                Text(localized("Каждые 30 минут", "Every 30 minutes")).tag(1800)
                Text(localized("Каждый час", "Every hour")).tag(3600)
                Text(localized("Каждые 4 часа", "Every 4 hours")).tag(14400)
                Text(localized("Каждые 8 часов", "Every 8 hours")).tag(28800)
                Text(localized("Раз в сутки", "Every day")).tag(86400)
                Text(localized("Раз в 3 дня", "Every 3 days")).tag(259200)
                Text(localized("Раз в неделю", "Every week")).tag(604800)
            }
            Toggle(
                localized("Спрашивать перед ручной очисткой", "Confirm manual clearing"),
                isOn: $session.prefs.confirmClear)
            HStack {
                note(
                    localized(
                        "\(session.history.count) из \(session.prefs.maxItems)",
                        "\(session.history.count) of \(session.prefs.maxItems)"))
                note(String(format: "%.2f ", Double(session.storageBytes) / Double(mebibyte)) + localized("МиБ", "MiB"))
                Spacer()
                Button(localized("Очистить историю", "Clear history")) { session.command?("clear") }.disabled(
                    session.history.isEmpty)
            }
        } footer: {
            note(
                localized(
                    "Лимит записи учитывает все форматы. Общий размер включает шифрование, заголовки и миниатюры. Закреплённые записи входят в оба лимита истории и остаются при автоматической очистке. Шаблоны и буфер сохраняются.",
                    "Per item counts all formats. Total size includes encryption, titles and previews. Pinned items count toward both history limits and survive automatic cleanup. Clearing history keeps snippets and the clipboard."
                ))
        }
    }

    private var minimumHistorySize: Int { min(4096, max(8, (session.pinnedBytes + mebibyte - 1) / mebibyte)) }

    @ViewBuilder private var menu: some View {
        Section(localized("Обычное меню", "Standard menu")) {
            Quantity(
                label: localized("Записей на верхнем уровне", "Items at top level"), value: $session.prefs.inlineCount,
                limits: 0...100)
            Quantity(
                label: localized("Записей в группе истории", "History items per group"),
                value: $session.prefs.folderSize,
                limits: 1...100)
            note(
                localized(
                    "Сначала показано   \(session.prefs.inlineCount)     В каждой группе   \(session.prefs.folderSize)",
                    "At top   \(session.prefs.inlineCount)     Per group   \(session.prefs.folderSize)"))
        }
        Section(localized("Меню и поиск", "Menu and search")) {
            Quantity(
                label: localized("Длина названия", "Title length"), value: $session.prefs.titleLength, limits: 1...1000)
            Toggle(
                localized("Показывать шаблоны первыми", "Snippets above history"), isOn: $session.prefs.snippetsFirst)
            Toggle(localized("Выделять первую запись", "Select first item"), isOn: $session.prefs.firstSelected)
            Toggle(localized("Показывать команду очистки", "Show Clear History"), isOn: $session.prefs.clearMenu)
        }
        Section(localized("Записи", "Items")) {
            Toggle(localized("Значки", "Icons"), isOn: $session.prefs.icons)
            if session.prefs.icons {
                Quantity(
                    label: localized("Размер значков в меню", "Menu icon size"), value: $session.prefs.menuIconSize,
                    limits: 12...32, unit: "pt")
            }
            Toggle(localized("Номера", "Numbers"), isOn: $session.prefs.numbers)
            Toggle(localized("Начинать с нуля", "Start at zero"), isOn: $session.prefs.startZero).disabled(
                !session.prefs.numbers)
            Toggle(localized("Выбор цифрами", "Select with number keys"), isOn: $session.prefs.numericShortcuts)
                .disabled(!session.prefs.numbers)
            Toggle(localized("Показывать подсказки", "Show tooltips"), isOn: $session.prefs.tooltips)
            if session.prefs.tooltips {
                Quantity(
                    label: localized("Длина подсказки", "Tooltip length"), value: $session.prefs.tipLength,
                    limits: 1...10000)
            }
        }
        Section(localized("Предпросмотр", "Previews")) {
            Toggle(localized("Показывать миниатюры", "Show thumbnails"), isOn: $session.prefs.thumbnails)
            if session.prefs.thumbnails {
                Quantity(
                    label: localized("Ширина", "Width"), value: $session.prefs.thumbWidth, limits: 1...512, unit: "pt")
                Quantity(
                    label: localized("Высота", "Height"), value: $session.prefs.thumbHeight, limits: 1...512, unit: "pt"
                )
            }
            note(
                localized(
                    "В поиске видно до 9 строк. Миниатюры занимают до 36 × 24 пунктов.",
                    "Search shows up to 9 rows. Thumbnails fit within 36 × 24 points."))
            Toggle(localized("Образцы цветов", "Color swatches"), isOn: $session.prefs.colors)
            if session.prefs.colors {
                Toggle(localized("Распознавать HEX без #", "Allow hex without #"), isOn: $session.prefs.bareHex)
                Toggle(localized("Названия цветов CSS", "CSS color names"), isOn: $session.prefs.cssNames)
            }
        }
    }
}

extension SettingsView {
    @ViewBuilder fileprivate var types: some View {
        Section(localized("Сохранять в историю", "Save to history")) {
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
            Toggle(localized("Добавлять снимки экрана", "Save screenshots"), isOn: $session.prefs.screenshots)
            if session.prefs.screenshots {
                note(
                    localized(
                        "У снимков с диска нет надёжного источника. Исключения по приложениям могут не сработать.",
                        "Saved screenshots have no reliable source app. App exclusions may not apply."))
                Toggle(
                    localized("Пропускать снимки без известного источника", "Skip screenshots with an unknown source"),
                    isOn: Binding(
                        get: { session.prefs.skipUnattributedScreenshots == true },
                        set: { session.prefs.skipUnattributedScreenshots = $0 }))
                if session.recordingUnavailable {
                    note(
                        localized(
                            "Не удалось запустить наблюдение за снимками", "Couldn’t start watching for screenshots"))
                }
            }
            Toggle(
                localized("Распознавать текст на изображениях", "Recognize text in images"), isOn: $session.prefs.ocr)
        } footer: {
            note(
                localized(
                    "Clips обрабатывает на Mac до 8 изображений за копирование. Отключение распознавания сохраняет прежний текст.",
                    "Clips processes up to 8 images per copy on this Mac. Turning recognition off keeps earlier results."
                ))
        }.disabled(!session.prefs.enabled.contains(.image))
        Section {
            Button(localized("Удалить миниатюры и распознанный текст", "Remove thumbnails and recognized text")) {
                confirmDerived = true
            }
        }
    }

    @ViewBuilder fileprivate var privacy: some View {
        Section {
            Toggle(
                localized("Пропускать конфиденциальные данные", "Skip confidential content"),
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
                localized("Пропускать копии с других устройств Apple", "Skip Universal Clipboard"),
                isOn: $session.prefs.excludeRemote)
            Toggle(
                localized("Копировать из Clips только на этот Mac", "Keep copies from Clips on this Mac"),
                isOn: Binding(get: { session.prefs.localOnly == true }, set: { session.prefs.localOnly = $0 }))
        } footer: {
            note(
                localized(
                    "Перед копированием паролей приостановите запись, поскольку некоторые приложения не помечают их как конфиденциальные",
                    "Pause recording before copying passwords because some apps don’t mark them as confidential"))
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
                    Text(name).help(id).accessibilityLabel(localized("\(name) исключено", "\(name) is excluded"))
                    Spacer()
                    Button {
                        removedExclusion = (id, name)
                        session.prefs.excluded.removeValue(forKey: id)
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless).accessibilityLabel(
                        localized("Убрать \(name) из исключений", "Remove \(name) from exclusions"))
                }
            }
            Button {
                addApplications()
            } label: {
                Label(localized("Добавить приложение", "Add app"), systemImage: "plus")
            }
            .buttonStyle(.borderless)
            if let removed = removedExclusion, session.prefs.excluded[removed.id] == nil {
                Button(localized("Вернуть \(removed.name) в исключения", "Exclude \(removed.name) again")) {
                    session.prefs.excluded[removed.id] = removed.name
                    removedExclusion = nil
                }
            }
            if !Set(Preferences().excluded.keys).isSubset(of: Set(session.prefs.excluded.keys)) {
                Button(localized("Восстановить стандартные исключения", "Restore default exclusions")) {
                    session.prefs.excluded.merge(Preferences().excluded) { current, _ in current }
                }
            }
        } header: {
            Text(localized("Запись из этих приложений отключена", "Recording is off for these apps"))
        } footer: {
            note(
                localized(
                    "Clips проверяет источник и активное приложение\nУже сохранённые записи остаются в истории",
                    "Clips checks the source and the active app\nExisting items stay in history"))
        }
    }

    fileprivate func addApplications() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.applicationBundle]
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = true
        picker.directoryURL = URL(fileURLWithPath: "/Applications")
        picker.prompt = localized("Добавить", "Add")
        guard picker.runModal() == .OK else { return }
        var values = session.prefs.excluded
        for url in picker.urls {
            if let id = Bundle(url: url)?.bundleIdentifier {
                values[id] = url.deletingPathExtension().lastPathComponent
            }
        }
        session.prefs.excluded = values
    }

    @ViewBuilder fileprivate var shortcuts: some View {
        if !session.keyErrors.isEmpty {
            Section(localized("Неактивные сочетания", "Inactive shortcuts")) {
                ForEach(session.keyErrors.keys.sorted(), id: \.self) { id in
                    if let folder = session.folders.first(where: { $0.hotKeyID == id }) {
                        Button(folder.displayName) { session.command?("edit." + folder.id.uuidString) }
                    } else if let action = KeyChord.actions.first(where: { $0.0 == id }) {
                        Text(action.1)
                    }
                }
                Button(localized("Повторить регистрацию", "Retry registration")) { session.registerShortcuts() }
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
            Text(localized("Глобальные сочетания", "Global shortcuts"))
        } footer: {
            note(
                localized(
                    "Нажмите ⌘, ⌥ или ⌃ вместе с другой клавишей\nДля отмены нажмите Esc",
                    "Use ⌘, ⌥ or ⌃ with another key\nPress Esc to cancel"))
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
            Text(localized("При выборе записи", "While selecting an item"))
        } footer: {
            note(
                localized(
                    "Удерживайте клавишу при выборе записи мышью или нажатием Return",
                    "Hold the assigned key while clicking an item or pressing Return"))
        }
    }

    fileprivate var displayVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
    @ViewBuilder fileprivate var about: some View {
        Section {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Clips").font(.title2).fontWeight(.semibold)
                    Text(localized("Версия ", "Version ") + displayVersion).foregroundStyle(.secondary).textSelection(
                        .enabled)
                }
                Spacer()
                Button {
                    session.copyVersion(displayVersion)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help(localized("Скопировать версию", "Copy version"))
                .accessibilityLabel(localized("Скопировать версию", "Copy version"))
            }
        } footer: {
            note(
                localized(
                    "История и шаблоны зашифрованы на этом Mac\nКлюч хранится в Связке ключей",
                    "History and snippets are encrypted on this Mac\nThe key is stored in Keychain"))
        }
        Section(localized("Обновления", "Updates")) {
            UpdateControls(updater: session.updater)
        }
        DisclosureGroup(localized("Проверка локальной папки", "Local folder checks")) {
            LabeledContent(localized("Папка с версиями", "Releases folder")) {
                if let url = session.prefs.updateDirectory {
                    Text(url.lastPathComponent).lineLimit(1).help(url.path)
                    Button {
                        session.prefs.updateDirectory = nil
                        session.prefs.checkEvery = 0
                        session.prefs.lastChecked = nil
                        session.updateSummary = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }.buttonStyle(.borderless).accessibilityLabel(localized("Убрать", "Clear"))
                }
                Button(localized("Выбрать", "Choose")) { session.command?("updateFolder") }
            }
            Picker(localized("Проверять", "Check for updates"), selection: $session.prefs.checkEvery) {
                Text(localized("Вручную", "Manually")).tag(0)
                Text(localized("Ежедневно", "Daily")).tag(86400)
                Text(localized("Еженедельно", "Weekly")).tag(604800)
                Text(localized("Ежемесячно", "Monthly")).tag(2_592_000)
            }.disabled(session.prefs.updateDirectory == nil)
            HStack {
                if session.checkingUpdate { ProgressView().controlSize(.small) }
                if let status = session.updateSummary {
                    note(status)
                } else if let date = session.prefs.lastChecked {
                    Text(date, style: .date).foregroundStyle(.secondary)
                }
                Spacer()
                Button(localized("Проверить папку", "Check folder")) { session.command?("manualUpdate") }
                    .disabled(session.checkingUpdate)
            }
            note(
                localized(
                    "Clips показывает найденную в папке версию в Finder",
                    "Clips shows newer versions from this folder in Finder"))
        }
    }
}

private struct UpdateControls: View {
    @ObservedObject var updater: AppUpdater

    var body: some View {
        Toggle(
            localized("Устанавливать обновления автоматически", "Install updates automatically"),
            isOn: Binding(get: { updater.automatic }, set: { updater.setAutomatic($0) })
        )
        .toggleStyle(.checkbox)
        .disabled(updater.isInstalling || (updater.status.busy && !updater.automatic))
        .help(
            localized(
                "Clips проверяет GitHub раз в сутки и перезапускается после установки",
                "Clips checks GitHub daily and restarts after installing an update"))
        HStack(spacing: 8) {
            if updater.status.busy { ProgressView().controlSize(.small) }
            Text(updater.status.detail)
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(localized("Проверить версию", "Check for Updates")) { updater.check() }
                .disabled(updater.status.busy)
            if case .ready = updater.status {
                Button(localized("Позже", "Later")) { updater.later() }
            }
            if case .available = updater.status {
                Button(localized("Установить и перезапустить", "Install and Restart")) { updater.download() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}
