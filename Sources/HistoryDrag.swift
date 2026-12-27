import AppKit
import os

/// Pasteboard providers can run off the main thread. They have no reference to
/// the user's general pasteboard or to any UI object. Revocation covers *all*
/// representations, including those not yet requested by the destination.
final class DragOffer: Sendable {
    private let state: OSAllocatedUnfairLock<Payload?>
    let captures: Set<UUID>
    init(body: Payload, captures: Set<UUID>) {
        state = OSAllocatedUnfairLock(initialState: body)
        self.captures = captures
    }
    func cancel() { state.withLock { $0 = nil } }
    func value(_ index: Int, type: BoardType) -> Data? {
        guard let body = state.withLock({ $0 }), body.items.indices.contains(index), body.filesAvailable else {
            return nil
        }
        return state.withLock { current in
            guard let current else { return nil }
            if type == .origin { return Data((current.source(at: index) ?? "").utf8) }
            if type == .remote, current.remote { return Data() }
            return current.items[index].first(where: { $0.type == type.rawValue })?.bytes
        }
    }

    private final class Provider: NSObject, NSPasteboardItemDataProvider {
        let offer: DragOffer
        let index: Int
        init(_ offer: DragOffer, _ i: Int) {
            self.offer = offer
            index = i
        }
        func pasteboard(
            _ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType
        ) {
            if let data = offer.value(index, type: type) { item.setData(data, forType: type) }
        }
    }

    @MainActor func objects() throws -> [NSPasteboardItem] {
        guard let body = state.withLock({ $0 }), body.filesAvailable else { throw Issue.unavailableFile }
        return try body.items.enumerated().map { index, group in
            let item = NSPasteboardItem()
            guard !group.isEmpty else { throw Issue.write }
            var types = group.map { BoardType($0.type) }
            if body.remote { types.append(.remote) }
            types.append(.origin)
            guard item.setDataProvider(Provider(self, index), forTypes: types) else {
                throw Issue.write
            }
            return item
        }
    }
}

extension Library {
    func drag(_ captures: [UUID], prefs: Preferences) throws -> DragOffer {
        guard !captures.isEmpty, Set(captures).count == captures.count else { throw Issue.noSelection }
        var groups = [[Flavor]]()
        var origins = [String]()
        var remote = false
        var budget = max(32, prefs.itemSize) * mebibyte
        let positions = Dictionary(uniqueKeysWithValues: records.indices.map { (records[$0].captureID, $0) })
        for capture in captures {
            guard let i = positions[capture], records[i].canGroup(prefs) else { throw Issue.privacy }
            let body = try payload(at: i)
            guard !body.concealed, !body.isExcluded(by: prefs),
                !(body.remote && (prefs.excludeRemote || body.kind == .files))
            else { throw Issue.privacy }
            guard body.filesAvailable else { throw Issue.unavailableFile }
            budget -= body.byteCount
            guard budget >= 0, groups.count + body.items.count <= 1000 else { throw Issue.tooLarge }
            groups.append(contentsOf: body.items)
            origins += body.items.indices.map { body.source(at: $0) ?? "" }
            remote = remote || body.remote
        }
        var offer = Payload(groups, source: origins.first, remote: remote)
        // A temporary offer already has the exact marker of each item.
        // String equality would merge canonically equivalent byte sequences.
        if origins.count > 1 { offer.itemSources = origins }
        return DragOffer(body: offer, captures: Set(captures))
    }
}
