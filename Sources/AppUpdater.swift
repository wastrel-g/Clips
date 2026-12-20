import Combine
import Foundation

@MainActor
final class AppUpdater: ObservableObject {
    enum Status: Equatable {
        case idle, checking, current
        case available(AppRelease)
        case downloading(String)
        case ready(String)
        case installing(String)
        case installed(String)
        case failed(UpdateError)

        var busy: Bool {
            switch self {
            case .checking, .downloading, .ready, .installing: return true
            default: return false
            }
        }
        var detail: String {
            switch self {
            case .idle: return localized("Обновления с GitHub", "Updates from GitHub")
            case .checking: return localized("Проверка версии", "Checking for updates")
            case .current: return localized("Установлена последняя версия", "You’re up to date")
            case .available(let item):
                return localized("Доступна версия \(item.version)", "Version \(item.version) is available")
            case .downloading(let version): return localized("Загрузка Clips ", "Downloading Clips ") + version
            case .ready:
                return localized(
                    "Закройте поиск и завершите редактирование для установки",
                    "Close search and finish editing to install")
            case .installing(let version): return localized("Установка Clips ", "Installing Clips ") + version
            case .installed(let version): return localized("Установлена версия ", "Updated to version ") + version
            case .failed(let reason):
                switch reason {
                case .connection: return localized("Не удалось связаться с GitHub", "Couldn’t reach GitHub")
                case .invalid: return localized("Обновление не прошло проверку", "Couldn’t verify this update")
                case .location:
                    return localized(
                        "Перенесите Clips в «Программы» через Finder", "Move Clips to Applications in Finder")
                case .unsupported:
                    return localized("Нужна более новая версия macOS", "A newer version of macOS is required")
                case .install: return localized("Не удалось заменить Clips", "Couldn’t replace Clips")
                case .restart: return localized("Не удалось перезапустить Clips", "Couldn’t relaunch Clips")
                case .notReady: return localized("Установка отложена", "Installation deferred")
                case .save: return localized("Сначала сохраните изменения", "Save your changes first")
                }
            }
        }
    }

    typealias Fetch = (URL, Int) async throws -> Data
    private static let preference = "updates.automatic"
    private static let nextCheck = "updates.nextCheck"
    private let defaults: UserDefaults?
    private let current: InstalledApp?
    private let fetch: Fetch
    private var task: Task<Void, Never>?
    private var pending: StagedUpdate?
    private var background = false
    private var due: Date
    @Published private(set) var automatic: Bool
    @Published private(set) var status = Status.idle
    var canRestart: ((Bool) -> Bool)?
    var install: ((StagedUpdate, Bool) async throws -> Void)?

    init(
        defaults: UserDefaults?, current: InstalledApp? = try? InstalledApp(at: Bundle.main.bundleURL),
        fetch: @escaping Fetch = ReleaseDownload.fetch
    ) {
        self.defaults = defaults
        self.current = current
        self.fetch = fetch
        automatic = defaults?.bool(forKey: Self.preference) ?? false
        due = defaults?.object(forKey: Self.nextCheck) as? Date ?? .distantPast
    }

    var isInstalling: Bool {
        if case .installing = status { return true }
        return false
    }
    func later() {
        guard case .ready = status, let pending else { return }
        self.pending = nil
        status = .available(pending.release)
        if automatic { schedule(after: 86400) }
        background = false
    }

    func setAutomatic(_ enabled: Bool) {
        guard enabled != automatic else { return }
        if case .installing = status { return }
        defaults?.set(enabled, forKey: Self.preference)
        automatic = enabled
        if enabled {
            if case .available(let release) = status {
                start(release, background: true)
            } else {
                due = .distantPast
                tick()
            }
        } else if background {
            stop()
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        pending = nil
        background = false
        status = .idle
    }

    func tick(now: Date = Date()) {
        guard task == nil else { return }
        if let staged = pending, let install, canRestart?(background) == true {
            pending = nil
            status = .installing(staged.release.version)
            task = Task {
                do {
                    guard !Task.isCancelled else { return }
                    guard canRestart?(background) == true else { throw UpdateError.notReady }
                    try await install(staged, background)
                } catch UpdateError.notReady {
                    pending = staged
                    status = .ready(staged.release.version)
                } catch {
                    fail(error, fallback: .install)
                }
                task = nil
            }
        } else if automatic && pending == nil && (now >= due || due.timeIntervalSince(now) > 86400) {
            start(nil, background: true)
        }
    }

    func check() { start(nil, background: false) }

    func download() {
        guard case .available(let release) = status else { return }
        start(release, background: false)
    }

    private func schedule(after seconds: TimeInterval) {
        due = Date().addingTimeInterval(seconds)
        defaults?.set(due, forKey: Self.nextCheck)
    }

    private func fail(_ error: Error, fallback: UpdateError) {
        status = .failed(error as? UpdateError ?? fallback)
        if automatic { schedule(after: 3600) }
    }

    private func start(_ item: AppRelease?, background: Bool) {
        guard defaults != nil, task == nil, !status.busy else { return }
        guard let current else {
            fail(UpdateError.invalid, fallback: .invalid)
            return
        }
        self.background = background
        status = item.map { .downloading($0.version) } ?? .checking
        task = Task {
            defer {
                if !Task.isCancelled {
                    task = nil
                    if pending != nil { tick() }
                }
            }
            do {
                try Task.checkCancellation()
                var update = item
                if update == nil {
                    let data = try await fetch(AppRelease.feed, AppRelease.maxFeedSize)
                    try Task.checkCancellation()
                    update = try AppRelease.latest(
                        from: data, key: current.key, identifier: current.identifier, currentVersion: current.version,
                        currentBuild: current.build)
                    schedule(after: 86400)
                }
                guard let update else {
                    status = .current
                    return
                }
                if !background && item == nil {
                    status = .available(update)
                    return
                }
                status = .downloading(update.version)
                let bytes = try await fetch(update.archive, update.size)
                try Task.checkCancellation()
                let staged = try await Task.detached(priority: .utility) {
                    do { return try StagedUpdate(archive: bytes, current: current, release: update) } catch let error
                        as UpdateError
                    { throw error } catch { throw UpdateError.install }
                }.value
                try Task.checkCancellation()
                pending = staged
                status = .ready(update.version)
            } catch {
                if !Task.isCancelled { fail(error, fallback: .connection) }
            }
        }
    }

    func didRelaunch() {
        guard let current else { return }
        status = .installed(current.version)
        schedule(after: 86400)
    }

    #if PREVIEW
        func preview(_ value: Status) { status = value }
    #endif
}
