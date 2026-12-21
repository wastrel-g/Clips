import AppKit
import CryptoKit
import SwiftUI

@MainActor
enum Preview {
    static var retained = [AnyObject]()
    static func inspect() throws {
        let session = try demo()
        session.prefs.theme = .light
        NSApp.bringClipsForward()
        let search = SearchPanel(session)
        let settings = SettingsWindow(session)
        let editor = EditorWindow(session)
        let menus = Menus(session)
        menus.update()
        session.refreshUI = { [weak menus] in menus?.update() }
        session.command = { id in
            switch id {
            case "edit": editor.show()
            case "search": search.open(.main)
            case "selectMany":
                search.hide()
                search.open(.history, selecting: true)
            case "cancelQueue": session.cancelQueue()
            case "settings": settings.show()
            case "pause": session.togglePause()
            case "clear": session.clear()
            case "quit": NSApp.terminate(nil)
            default: break
            }
        }
        retained = [session, search, settings, editor, menus]
        let eventHandler = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.modifierFlags.intersection([.command, .option, .control, .shift]) == [.command] {
                switch event.keyCode {
                case 18:
                    search.open(.main)
                    return nil
                case 19:
                    search.hide()
                    editor.show()
                    return nil
                case 20:
                    search.hide()
                    settings.show()
                    return nil
                default: break
                }
            }
            return event
        }
        if let eventHandler { retained.append(eventHandler as AnyObject) }
        if CommandLine.arguments.contains("--paste-settings") {
            session.needsAccessibility = true
            settings.show(.general)
        } else if CommandLine.arguments.contains("--settings") {
            settings.show(.shortcuts)
        } else {
            search.open(.main, at: NSPoint(x: 240, y: 650))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 600) { NSApp.terminate(nil) }
    }
    static func demo(english: Bool = false) throws -> Session {
        let lib = try Library(Vault(key: SymmetricKey(size: .bits256)))
        let p = Preferences()
        let models =
            english
            ? [
                "Check for updates", "Shopping list", "Saturday at noon", "Photos from the trip", "Presentation.key",
                "#3481F6", "The new build is ready to test", "Weekend itinerary", "Contract documents",
                "https://developer.apple.com", "Meeting on Thursday at 11:30", "Thanks, I got the files",
            ]
            : [
                "Проверить обновления", "Список покупок", "Суббота в 12:00", "Фотографии с поездки", "Презентация.key",
                "#3481F6", "Новая версия готова к проверке", "Маршрут на выходные", "Документы для договора",
                "https://developer.apple.com", "Встреча в четверг в 11:30", "Спасибо, всё получил",
            ]
        let start = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: Date()) ?? Date()
        for (i, s) in models.enumerated() {
            var body = Payload(text: s)
            if s.hasPrefix("https://") { body.items[0].append(Flavor(BoardType.URL.rawValue, Data(s.utf8))) }
            if s.hasSuffix(".key") {
                body = Payload([
                    [Flavor(BoardType.fileURL.rawValue, URL(fileURLWithPath: "/example/" + s).dataRepresentation)]
                ])
            }
            try lib.insert(body, prefs: p, date: start.addingTimeInterval(Double(i) * 150))
        }
        let folders =
            english
            ? [
                Folder(
                    name: "Email",
                    snippets: [
                        Snippet(
                            name: "Quick reply",
                            text:
                                "Hi,\n\nThanks for sending the files. I’ll take a look and get back to you this afternoon.\n\nBest,\nAlex"
                        ),
                        Snippet(name: "Signature", text: "Best,\nAlex"),
                        Snippet(name: "Meeting", text: "Does Thursday at 11:30 work for you?"),
                    ]),
                Folder(
                    name: "Work",
                    snippets: [
                        Snippet(name: "Date", text: "{{date:yyyy-MM-dd}}", macros: true),
                        Snippet(name: "Link", text: "[{{cursor}}]({{clipboard}})", macros: true),
                    ]),
                Folder(name: "Addresses", snippets: [Snippet(name: "Street", text: "84 Pine Street")]),
            ]
            : [
                Folder(
                    name: "Переписка",
                    snippets: [
                        Snippet(
                            name: "Ответ на письмо",
                            text:
                                "Добрый день\n\nСпасибо за материалы, вернусь с ответом к вечеру\n\nС уважением,\nМихаил"
                        ),
                        Snippet(name: "Подпись", text: "С уважением,\nМихаил"),
                        Snippet(name: "Встреча", text: "Подойдёт четверг в 11:30?"),
                    ]),
                Folder(
                    name: "Работа",
                    snippets: [
                        Snippet(name: "Дата", text: "{{date:dd.MM.yyyy}}", macros: true),
                        Snippet(name: "Ссылка", text: "[{{cursor}}]({{clipboard}})", macros: true),
                    ]),
                Folder(name: "Адреса", snippets: [Snippet(name: "Улица", text: "Лесная улица")]),
            ]
        try lib.saveFolders(folders)
        let app = try Session(library: lib, board: NSPasteboard.withUniqueName(), defaults: nil, demo: true)
        app.prefs.language = english ? .en : .ru
        return app
    }
    static func export(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let app = try demo()
        let search = SearchPanel(app)
        let settings = SettingsWindow(app)
        let editor = EditorWindow(app)
        func snapshot(_ window: NSWindow, _ name: String, content: Bool = false) throws {
            RunLoop.current.run(until: Date().addingTimeInterval(0.20))
            guard let body = window.contentView, let frame = content ? body : body.superview else { throw Issue.read }
            frame.layoutSubtreeIfNeeded()
            guard let image = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { throw Issue.read }
            frame.cacheDisplay(in: frame.bounds, to: image)
            guard let data = image.representation(using: .png, properties: [:]) else { throw Issue.write }
            try data.write(to: dir.appendingPathComponent(name + ".png"))
        }
        // A separate synthetic session keeps the standard panel references
        // independent from the opt-in zoom, queue, and action sheets.
        func actionPreviews() throws {
            let client = try demo()
            defer { try? client.finish() }
            let picker = SearchPanel(client)
            let json = #"{"status":"готово","values":[7,12.5,false],"data":{"name":"Clips","date":null}}"#
            let link = "https://example.org/article?chapter=2&utm_source=news&chapter=3#intro"
            let example = "Clips • Пример " + SettingsView.aboutVersion(Bundle.main.infoDictionary).label
            let mark = try LocalQR.generate(example)
            func preview(_ command: SmartAction, _ payload: Payload, _ name: String) throws {
                let sheet = CopyPanel(.smart(command, 0))
                defer { sheet.close() }
                sheet.show(payload, prefs: client.prefs)
                if case .image = command {
                    try snapshot(sheet.window, name + "-settings")
                    sheet.render(recipe: ImageRecipe())
                }
                let end = Date().addingTimeInterval(6)
                while !sheet.ready && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                guard sheet.ready else { throw Issue.read }
                try snapshot(sheet.window, name)
            }
            let advanced = SettingsWindow(client)
            client.prefs.destinations = [
                "org.example.notes": PasteRule(name: "Notes", style: .plain),
                "org.example.editor": PasteRule(name: "Editor", style: .original, enabled: false),
            ]
            func preferences(_ name: String) throws {
                advanced.show(.general)
                let view = SettingsView(session: client, pane: .general, expandedGeneral: true)
                advanced.window.contentView = NSHostingView(rootView: view)
                advanced.window.setContentSize(NSSize(width: 636, height: 828))
                try snapshot(advanced.window, name)
                advanced.window.orderOut(nil)
            }
            for theme in [Theme.light, Theme.dark] {
                client.prefs.theme = theme
                let prefix = theme.rawValue + "-"
                try preferences(prefix + "advanced")
                client.prefs.panelScale = 6
                client.prefs.monoPreview = true
                client.beginCollection()
                picker.open(.history)
                picker.setFilter(HistoryFilter(kind: .text, period: .today))
                try snapshot(picker.window, prefix + "large", content: true)
                picker.hide()
                client.cancelQueue()
                try preview(.json(.pretty), Payload(text: json), prefix + "syntax")
                client.prefs.panelScale = 0
                try preview(.cleanURL, Payload(text: link), prefix + "link")
                try preview(.layout(.en, .uk), Payload(text: "Vbcnj vhbq"), prefix + "layout")
                try preview(.color(.hsl), Payload(text: "#076DF2C0"), prefix + "color")
                try preview(.qr(link: false), Payload(text: example), prefix + "qr")
                try preview(.image, mark.payload, prefix + "image")
            }
            client.prefs.language = .de
            advanced.refreshLanguage()
            try preferences("advanced-de")
            try preview(.image, mark.payload, "compact-de")
        }
        try actionPreviews()
        if CommandLine.arguments.contains("--actions-only") {
            try app.finish()
            return
        }
        func key(
            _ code: UInt16, _ chars: String = "", modifiers: NSEvent.ModifierFlags = [], in picker: SearchPanel? = nil
        ) throws {
            let panel = picker ?? search
            guard
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                    windowNumber: panel.window.windowNumber, context: nil, characters: chars,
                    charactersIgnoringModifiers: chars,
                    isARepeat: false, keyCode: code), panel.route(event)
            else { throw Issue.noSelection }
        }
        func batchPreviews(_ panel: SearchPanel, _ session: Session, _ prefix: String) throws {
            // The store completion and the panel's selection update can arrive on separate run loop passes.
            func waitForPanel(_ ready: () -> Bool) throws {
                let deadline = Date().addingTimeInterval(3)
                while !ready() {
                    guard Date() < deadline else { throw Issue.noSelection }
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                }
            }
            panel.open(.history)
            try key(125, in: panel)
            try key(35, modifiers: .command, in: panel)
            try waitForPanel { session.pinnedCount == 1 && panel.selection == 0 }
            try snapshot(panel.window, prefix + "-pinned", content: true)
            guard panel.selection == 0, session.pinnedCount == 1 else { throw Issue.noSelection }
            try key(37, modifiers: .command, in: panel)
            for code: UInt16 in [49, 125, 125, 49, 125, 49] { try key(code, in: panel) }
            try snapshot(panel.window, prefix + "-selection", content: true)
            guard panel.marked.count == 3 else { throw Issue.noSelection }
            try key(34, modifiers: .command, in: panel)
            try snapshot(panel.window, prefix + "-joined", content: true)
            guard panel.previewing else { throw Issue.noSelection }
            try key(53, in: panel)
            try key(36, modifiers: .option, in: panel)
            try waitForPanel { session.pasteQueue?.remaining.count == 2 && !panel.visible }
            panel.open(.main)
            try snapshot(panel.window, prefix + "-queue", content: true)
            panel.hide()
            session.cancelQueue()
            if let pin = session.history.first(where: \.isPinned) { session.setPinned(false, captureID: pin.captureID) }
            try waitForPanel { session.pinnedCount == 0 }
        }
        for mode in [Theme.light, Theme.dark] {
            app.prefs.theme = mode
            let prefix = mode.rawValue + "-"
            search.open(.main)
            try snapshot(search.window, prefix + "panel", content: true)
            guard search.count == 18, search.selection == 0 else { throw Issue.noSelection }
            try key(125)
            guard search.selection == 1 else { throw Issue.noSelection }
            try key(126)
            try key(126)
            guard search.selection == search.count - 1 else { throw Issue.noSelection }
            try key(125)
            guard search.selection == 0 else { throw Issue.noSelection }
            let top = search.window.frame.maxY
            search.searchFor("письмо")
            try snapshot(search.window, prefix + "match", content: true)
            guard search.count == 1, search.selection == 0, abs(top - search.window.frame.maxY) < 1 else {
                throw Issue.noSelection
            }
            search.searchFor("несуществующая запись")
            try snapshot(search.window, prefix + "empty", content: true)
            guard search.count == 0, search.selection == -1 else { throw Issue.noSelection }
            try key(53)
            guard search.visible && search.count == 18 else { throw Issue.noSelection }
            try key(53)
            guard !search.visible else { throw Issue.noSelection }
            search.open(.snippets)
            guard search.count == 6 else { throw Issue.noSelection }
            try snapshot(search.window, prefix + "snippets", content: true)
            try key(36)
            RunLoop.main.run(until: Date().addingTimeInterval(0.10))
            guard !search.visible, app.board.string(forType: .string) == app.folders[0].snippets[0].text else {
                throw Issue.write
            }
            editor.show()
            try snapshot(editor.window, prefix + "editor")
            editor.window.orderOut(nil)
            for pane in SettingsPane.allCases {
                settings.show(pane)
                try snapshot(settings.window, prefix + pane.rawValue)
            }
            app.needsAccessibility = true
            settings.show(.general)
            try snapshot(settings.window, prefix + "start")
            app.needsAccessibility = false
            settings.show(.about)
            let example = AppRelease(
                identifier: "preview", version: "1.0.5", build: 6, size: 1, sha256: Data(count: 32))
            for (name, state) in [
                ("check", AppUpdater.Status.checking), ("available", .available(example)), ("current", .current),
                ("offline", .failed(.connection)),
            ] {
                app.updater.preview(state, scheduled: name == "current" || name == "offline")
                try snapshot(settings.window, prefix + "update-" + name)
            }
            app.updater.preview(.idle)
            settings.window.orderOut(nil)
        }
        app.prefs.theme = .light
        app.prefs.icons = true
        search.open(.history)
        try snapshot(search.window, "with-icons", content: true)
        app.prefs.icons = false
        app.prefs.numbers = false
        try snapshot(search.window, "without-numbers", content: true)
        guard search.count == 12, search.selection == 0 else { throw Issue.noSelection }
        app.prefs.numbers = true
        app.prefs.numericShortcuts = true
        try key(19, "2")
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        guard !search.visible, app.board.string(forType: .string) == "Встреча в четверг в 11:30" else {
            throw Issue.write
        }
        try batchPreviews(search, app, "light")
        app.prefs.theme = .dark
        try batchPreviews(search, app, "dark")
        app.prefs.language = .en
        app.prefs.theme = .light
        settings.refreshLanguage()
        settings.show(.general)
        try snapshot(settings.window, "english-general")
        app.needsAccessibility = true
        settings.show(.general)
        try snapshot(settings.window, "english-start")
        app.prefs.theme = .dark
        let frame = settings.window.frame
        settings.window.setContentSize(NSSize(width: SettingsWindow.minimumWidth, height: 522))
        try snapshot(settings.window, "english-start-dark")
        settings.show(.about)
        app.updater.preview(
            .available(
                AppRelease(
                    identifier: "preview", version: "1.0.5", build: 6, size: 1, sha256: Data(count: 32))))
        try snapshot(settings.window, "english-update")
        app.updater.preview(.idle)
        settings.window.setFrame(frame, display: false)
        app.prefs.theme = .light
        app.needsAccessibility = false
        settings.window.orderOut(nil)
        let emptySession = try Session(
            library: Library(Vault(key: SymmetricKey(size: .bits256))), board: .withUniqueName(), defaults: nil,
            demo: true)
        emptySession.prefs.language = .ru
        let first = SearchPanel(emptySession)
        first.open(.main)
        try snapshot(first.window, "initial", content: true)
        first.hide()
        let newEditor = EditorWindow(emptySession)
        newEditor.show()
        try snapshot(newEditor.window, "new-editor")
        emptySession.prefs.theme = .dark
        try snapshot(newEditor.window, "dark-new-editor")
        emptySession.prefs.theme = .light
        newEditor.state.appendSnippet()
        try snapshot(newEditor.window, "new-snippet")
        guard newEditor.state.item != nil else { throw Issue.missing }
        newEditor.window.setContentSize(NSSize(width: 760, height: 370))
        try snapshot(newEditor.window, "small-editor")
        newEditor.window.orderOut(nil)
        try emptySession.finish()
        try app.finish()
        let english = try demo(english: true)
        let englishPanel = SearchPanel(english)
        let englishEditor = EditorWindow(english)
        for theme in [Theme.light, Theme.dark] {
            english.prefs.theme = theme
            englishPanel.open(.main)
            try snapshot(englishPanel.window, theme.rawValue + "-panel-en", content: true)
            englishPanel.hide()
            try batchPreviews(englishPanel, english, theme.rawValue + "-en")
            englishEditor.show()
            try snapshot(englishEditor.window, theme.rawValue + "-editor-en")
            englishEditor.window.orderOut(nil)
        }
        let localizedSettings = SettingsWindow(english)
        let originalItems = settings.window.toolbar?.items.map(\.itemIdentifier)
        guard Language.catalogs.count == 9 else { throw Issue.read }
        for language in Language.supported {
            english.prefs.language = language
            localizedSettings.refreshLanguage()
            guard let toolbar = localizedSettings.window.toolbar,
                toolbar.items.map(\.itemIdentifier) == localizedSettings.toolbarDefaultItemIdentifiers(toolbar),
                toolbar.items.count == SettingsPane.allCases.count,
                settings.window.toolbar?.items.map(\.itemIdentifier) == originalItems
            else { throw Issue.read }
            for theme in [Theme.light, Theme.dark] {
                english.prefs.theme = theme
                let prefix = "qa-" + language.rawValue + "-" + theme.rawValue + "-"
                let editCopy = CopyPanel(.edit)
                let text = language == .fa ? "نسخهٔ Clips 1.1.4\nآزمایش ۱۲۳" : "Clips\n123"
                editCopy.show(Payload(text: text), prefs: english.prefs)
                try snapshot(editCopy.window, prefix + "edit-copy")
                editCopy.close()
                let qr = CopyPanel(.qr(0))
                qr.show(Payload(text: "invalid"), prefs: english.prefs)
                try snapshot(qr.window, prefix + "qr-error")
                qr.close()
                englishPanel.open(.main)
                englishPanel.setFilter(HistoryFilter(kind: .text, period: .today))
                try snapshot(englishPanel.window, prefix + "filter", content: true)
                try key(125, in: englishPanel)
                try key(126, in: englishPanel)
                try key(53, in: englishPanel)
                guard !englishPanel.visible else { throw Issue.noSelection }
                englishPanel.open(.history, selecting: true)
                try key(49, in: englishPanel)
                try snapshot(englishPanel.window, prefix + "selection", content: true)
                englishPanel.hide()
                english.beginCollection()
                englishPanel.open(.history)
                try snapshot(englishPanel.window, prefix + "collect", content: true)
                englishPanel.hide()
                english.cancelQueue()
                englishEditor.show()
                try snapshot(englishEditor.window, prefix + "editor")
                englishEditor.window.orderOut(nil)
                for pane in SettingsPane.allCases {
                    localizedSettings.show(pane)
                    try snapshot(localizedSettings.window, prefix + pane.rawValue)
                }
                let size = localizedSettings.window.contentView?.bounds.size ?? NSSize(width: 636, height: 548)
                localizedSettings.window.setContentSize(NSSize(width: SettingsWindow.minimumWidth, height: 548))
                english.prefs.economicalPolling = true
                localizedSettings.show(.history)
                try snapshot(localizedSettings.window, prefix + "history-economy")
                english.prefs.economicalPolling = nil
                english.updater.preview(.failed(.connection), scheduled: true)
                localizedSettings.show(.about)
                try snapshot(localizedSettings.window, prefix + "update-schedule")
                english.updater.preview(.idle)
                localizedSettings.window.setContentSize(size)
                localizedSettings.window.orderOut(nil)
            }
        }
        try english.finish()
        print("Rendered both appearances in isolated sessions")
    }
}
