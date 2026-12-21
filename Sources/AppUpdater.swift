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
            case .idle: return tr("updates.from.github")
            case .checking: return tr("checking.for.updates")
            case .current: return tr("you.re.up.to.date")
            case .available(let item):
                return tr("version.is.available", item.version)
            case .downloading(let version): return tr("downloading.clips") + version
            case .ready:
                return tr("close.search.and.finish.editing.to")
            case .installing(let version): return tr("installing.clips") + version
            case .installed(let version): return tr("updated.to.version") + version
            case .failed(let reason):
                switch reason {
                case .connection: return tr("couldn.t.reach.github")
                case .invalid: return tr("couldn.t.verify.this.update")
                case .location:
                    return tr("move.clips.to.applications.in.finder")
                case .unsupported:
                    return tr("a.newer.version.of.macos.is")
                case .install: return tr("couldn.t.replace.clips")
                case .restart: return tr("couldn.t.relaunch.clips")
                case .notReady: return tr("installation.deferred")
                case .save: return tr("save.your.changes.first")
                }
            }
        }
    }

    enum Interval: Int, CaseIterable {
        case daily = 86400
        case weekly = 604800
        case monthly = 2_592_000
        var seconds: TimeInterval { TimeInterval(rawValue) }
        var label: String {
            switch self {
            case .daily: return tr("daily")
            case .weekly: return tr("weekly")
            case .monthly: return tr("monthly")
            }
        }
    }

    typealias Fetch = (URL, Int) async throws -> Data
    private static let preference = "updates.automatic"
    private static let nextCheck = "updates.nextCheck"
    private static let frequency = "updates.interval"
    private static let lastCheck = "updates.lastSuccess"
    private static let retry = "updates.retry"
    private let defaults: UserDefaults?
    private let current: InstalledApp?
    private let fetch: Fetch
    private var task: Task<Void, Never>?
    private var pending: StagedUpdate?
    private var background = false
    private var due: Date
    @Published private(set) var automatic: Bool { didSet { scheduleChanged?() } }
    @Published private(set) var interval: Interval
    @Published private(set) var lastSuccessfulCheck: Date?
    @Published private(set) var status = Status.idle { didSet { scheduleChanged?() } }
    var scheduleChanged: (() -> Void)?
    var nextMaintenance: Date? {
        if pending != nil { return .distantPast }
        guard automatic, !status.busy else { return nil }
        return due.timeIntervalSinceNow > interval.seconds ? .distantPast : due
    }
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
        interval = Interval(rawValue: defaults?.integer(forKey: Self.frequency) ?? 0) ?? .daily
        lastSuccessfulCheck = defaults?.object(forKey: Self.lastCheck) as? Date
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
        if automatic { schedule() }
        background = false
    }

    func setInterval(_ value: Interval) {
        guard !isInstalling, interval != value else { return }
        // Keep the original anchor even when the user changes the setting
        // repeatedly. A pending retry retains its shorter deadline.
        let anchor = due.addingTimeInterval(-interval.seconds)
        interval = value
        defaults?.set(value.rawValue, forKey: Self.frequency)
        if due != .distantPast && defaults?.bool(forKey: Self.retry) != true {
            schedule(from: anchor)
        }
        if automatic { tick() }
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
        } else if automatic && pending == nil && (now >= due || due.timeIntervalSince(now) > interval.seconds) {
            start(nil, background: true)
        }
    }

    func check() { start(nil, background: false) }

    func download() {
        guard case .available(let release) = status else { return }
        start(release, background: false)
    }

    private func schedule(from date: Date = Date(), retry: Bool = false) {
        due = date.addingTimeInterval(retry ? 3600 : interval.seconds)
        defaults?.set(due, forKey: Self.nextCheck)
        defaults?.set(retry, forKey: Self.retry)
        scheduleChanged?()
    }

    private func fail(_ error: Error, fallback: UpdateError) {
        status = .failed(error as? UpdateError ?? fallback)
        if automatic { schedule(retry: true) }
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
                    let verified = Date()
                    lastSuccessfulCheck = verified
                    defaults?.set(verified, forKey: Self.lastCheck)
                    schedule(from: verified)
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
        schedule()
    }

    #if PREVIEW
        func preview(_ value: Status, scheduled: Bool = false) {
            status = value
            automatic = scheduled
            interval = scheduled ? .weekly : .daily
            lastSuccessfulCheck = scheduled ? Date(timeIntervalSince1970: 1_798_000_000) : nil
        }
    #endif
}
