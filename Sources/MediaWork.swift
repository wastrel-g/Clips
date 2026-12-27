import CryptoKit
import Foundation
import os

extension Media {
    /// Capture the version, without opening files or decoding pixels on the storage queue.
    struct Input: Sendable {
        let revision: Data
        private let files: [String: FileStamp]
        init?(_ payload: Payload, prefs: Preferences) {
            guard !payload.concealed, prefs.enabled.contains(.image), prefs.ocr || prefs.thumbnails,
                !payload.isExcluded(by: prefs), !(prefs.excludeRemote && payload.remote)
            else { return nil }
            var hash = SHA256()
            var stamps = [String: FileStamp]()
            var count = 0
            var budget = prefs.itemSize * mebibyte
            for (index, group) in payload.items.enumerated() {
                if count >= 8 || budget <= 0 { break }
                if let image = group.first(where: { BoardType($0.type).kind == .image }) {
                    guard !image.bytes.isEmpty, image.bytes.count <= budget else { continue }
                    hash.update(data: Data("\(index):\(image.bytes.count):".utf8))
                    hash.update(data: image.bytes)
                    budget -= image.bytes.count
                } else if !payload.remote, let file = group.first(where: { BoardType($0.type) == .fileURL }),
                    let url = Payload.localFile(file.bytes), Media.isImageName(url.lastPathComponent),
                    let stamp = FileStamp(url.path), stamp.size > 0, stamp.size <= budget
                {
                    stamps[url.path] = stamp
                    hash.update(
                        data: Data(
                            "\(index):\(stamp.device):\(stamp.inode):\(stamp.size):\(stamp.modified):\(stamp.changed):"
                                .utf8))
                    budget -= Int(stamp.size)
                } else {
                    continue
                }
                count += 1
            }
            guard count > 0 else { return nil }
            // OCR prefixes are different for individual images and groups.
            hash.update(data: Data("group:\(payload.items.count > 1)".utf8))
            revision = Data(hash.finalize())
            files = stamps
        }
        var isCurrent: Bool { files.allSatisfy { FileStamp($0.key) == $0.value } }

        func includes(_ destination: URL) -> Bool {
            guard !files.isEmpty, let target = FileStamp(destination.path) else { return false }
            return files.values.contains { $0.device == target.device && $0.inode == target.inode }
        }
    }

    struct Output: Sendable {
        var thumbnail: Data?
        var text: String?
        var scanned: Int?
        var reusedText = false
    }
}

/// One decoder at a time. Waiting requests retain only identifiers and file stamps.
/// Coalesce identical images even when history is configured to keep duplicates.
@MainActor
final class MediaWork {
    struct Member: Sendable {
        let id: UUID
        let capture: UUID
        let previous: Data?
    }
    private struct Request {
        let input: Media.Input
        var members: [UUID: Member]
        var force: Bool
        var thumbnail: Data?
    }
    final class Ticket: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: true)
        var valid: Bool { state.withLock { $0 } }
        func cancel() { state.withLock { $0 = false } }
    }
    let queue = DispatchQueue(label: "dev.wstrl.Clips.recognition", qos: .utility)
    private var ticket = Ticket()
    private var requests = [Data: Request]()
    private var order = [Data]()
    private var running = false
    // Keep only identifiers and revision hashes beyond the decoder window.
    // Re-open a complete, authenticated original on the store queue, checking
    // the capture and file identity again before allowing any later work.
    private struct Deferred: Sendable {
        let capture: UUID
        let revision: Data
        let force: Bool
    }
    private var deferred = [Deferred]()
    private var reloading: Deferred?
    var readyCount: Int { requests.count }
    var pending: Int { requests.count + deferred.count + (reloading == nil ? 0 : 1) }
    var pendingCopies: Int {
        requests.values.reduce(deferred.count + (reloading == nil ? 0 : 1)) { $0 + $1.members.count }
    }

    private func retry(_ session: Session) {
        guard !deferred.isEmpty, reloading == nil, !session.blocked else { return }
        let job = deferred.removeFirst()
        reloading = job
        let prefs = session.prefs
        let token = ticket
        session.store.perform(
            { lib -> Media.Input? in
                guard token.valid, let clip = lib.records.first(where: { $0.captureID == job.capture }),
                    clip.canGroup(prefs)
                else { return nil }
                let body = try lib.payload(clip.id)
                guard token.valid, let input = Media.Input(body, prefs: prefs), input.revision == job.revision
                else { return nil }
                return input
            },
            completion: { [weak self, weak session] result in
                guard let self, let session, token.valid else { return }
                self.reloading = nil
                defer { self.processNext(session) }
                do {
                    guard !session.blocked, let input = try result.get(),
                        let clip = session.history.first(where: { $0.captureID == job.capture })
                    else {
                        if job.force && !session.blocked { session.report(Issue.changed) }
                        return
                    }
                    self.schedule(input, for: clip, in: session, force: job.force)
                } catch { session.report(error) }
            })
    }

    func cancel() {
        ticket.cancel()
        ticket = Ticket()
        requests.removeAll()
        order.removeAll()
        reloading = nil
        deferred.removeAll()
    }

    func schedule(_ input: Media.Input, for clip: Clip, in session: Session, force: Bool = false) {
        guard !session.blocked, clip.canGroup(session.prefs),
            force || (session.prefs.thumbnails && clip.thumbnail == nil)
                || (session.prefs.ocr && clip.recognized == nil)
        else { return }
        // A single repeated image can outlive many generations of a short
        // history while Vision is busy. Drop evicted members as well as jobs.
        if pendingCopies >= session.prefs.maxItems || readyCount >= 64 {
            let live = Set(session.history.map(\.captureID))
            deferred.removeAll { !live.contains($0.capture) }
            let active = running ? order.first : nil
            for key in order {
                guard let members = requests[key]?.members else { continue }
                let remaining = members.filter { live.contains($0.value.capture) }
                if remaining.isEmpty && key != active {
                    requests.removeValue(forKey: key)
                } else {
                    requests[key]?.members = remaining
                }
            }
            order.removeAll { requests[$0] == nil }
        }
        let key = input.revision
        if requests[key] == nil {
            guard readyCount < 64 else {
                let job = Deferred(capture: clip.captureID, revision: key, force: force)
                if let index = deferred.firstIndex(where: { $0.capture == job.capture }) {
                    if force { deferred[index] = job }
                } else {
                    if deferred.isEmpty { session.notify(tr("media.deferred")) }
                    deferred.append(job)
                }
                return
            }
            requests[key] = Request(input: input, members: [:], force: force)
            order.append(key)
        }
        if force { requests[key]?.force = true }
        requests[key]?.members[clip.id] = Member(id: clip.id, capture: clip.captureID, previous: clip.imageRevision)
        processNext(session)
    }

    private func processNext(_ session: Session) {
        guard !running else { return }
        guard let key = order.first, let work = requests[key] else {
            retry(session)
            return
        }
        running = true
        let store = session.store
        let p = session.prefs
        let ticket = self.ticket
        let input = work.input
        let force = work.force
        let thumbnail = work.thumbnail
        let members = work.members
        queue.async { [weak self, weak session] in
            let result: Media.Output? = autoreleasepool {
                guard ticket.valid, input.isCurrent else { return nil }
                var output = Media.Output(thumbnail: thumbnail)
                var original: Payload?
                do {
                    try store.finish { lib in
                        guard ticket.valid,
                            let clip = lib.records.first(where: {
                                // The first member can have been deleted while a second,
                                // identical capture was waiting behind the same decoder.
                                ($0.imageRevision == key || $0.captureID == members[$0.id]?.capture) && $0.canGroup(p)
                            })
                        else { return }
                        for saved in lib.records where saved.imageRevision == key && saved.canGroup(p) {
                            if p.thumbnails && output.thumbnail == nil { output.thumbnail = saved.thumbnail }
                            if p.ocr && !force && saved.recognized != nil && output.text == nil {
                                output.text = try lib.fullRecognition(saved)
                                output.scanned = saved.scannedImages
                                output.reusedText = true
                            }
                            if (!p.thumbnails || output.thumbnail != nil) && (!p.ocr || output.text != nil) { break }
                        }
                        if (p.thumbnails && output.thumbnail == nil) || (p.ocr && output.text == nil) {
                            original = try lib.payload(clip.id)
                        }
                    }
                } catch { return nil }
                if let original {
                    guard ticket.valid, input.isCurrent else { return nil }
                    let images = Media.images(original, prefs: p)
                    guard ticket.valid, input.isCurrent else { return nil }
                    if p.ocr && output.text == nil {
                        let text = images.recognizeAll(isCurrent: { ticket.valid && input.isCurrent }) { image in
                            if p.thumbnails && output.thumbnail == nil { output.thumbnail = Media.preview(image) }
                        }
                        output.text = text
                        output.scanned = images.entries.count
                    }
                    if p.thumbnails && output.thumbnail == nil && ticket.valid && input.isCurrent {
                        output.thumbnail = images.entries.first.flatMap { Media.preview($0.data) }
                    }
                }
                return ticket.valid && input.isCurrent ? output : nil
            }
            DispatchQueue.main.async { [weak self, weak session] in
                guard let self, let session else { return }
                self.running = false
                defer { self.processNext(session) }
                guard ticket.valid, let request = self.requests[key] else { return }
                // A manual rescan can arrive while a duplicate is reusing old,
                // possibly truncated text. Keep the preview but require fresh OCR.
                if request.force, let result, result.reusedText {
                    self.requests[key]?.thumbnail = result.thumbnail
                    return
                }
                self.requests.removeValue(forKey: key)
                self.order.removeFirst()
                guard let result, !session.blocked, result.thumbnail != nil || result.text != nil else {
                    if request.force { session.report(Issue.read) }
                    return
                }
                if request.force && result.text == nil { session.report(Issue.read) }
                let prefs = session.prefs
                if request.force { session.extendedSearch.clear() }
                let targets = request.members
                session.modify { lib in
                    for target in targets.values where ticket.valid {
                        try lib.attachMedia(
                            to: target.capture, expected: target.previous, input: input, result: result, prefs: prefs)
                    }
                }
            }
        }
    }
}
