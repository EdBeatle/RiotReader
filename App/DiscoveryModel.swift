import SwiftUI

/// Feeds and their entries, for the Discovery screens.
@MainActor
final class DiscoveryModel: ObservableObject {
    /// How often to look for new entries while the app is open, in minutes.
    static let intervals = [15, 30, 60, 180, 360, 0]
    static func label(_ minutes: Int) -> String {
        switch minutes {
        case 0: return "Only by hand"
        case ..<60: return "Every \(minutes) minutes"
        case 60: return "Every hour"
        default: return "Every \(minutes / 60) hours"
        }
    }

    @Published private(set) var feeds: [Feed] = []
    @Published private(set) var unread: [String: Int] = [:]
    @Published private(set) var entries: [FeedEntry] = []
    @Published private(set) var isLoaded = false
    /// How many feeds are still being checked.
    @Published private(set) var remaining = 0
    @Published private(set) var size: Int64 = 0
    @Published var message: String?
    @Published var query = FeedQuery() { didSet { if query != oldValue { search(after: query.text == oldValue.text ? 0 : 0.25) } } }
    @Published var interval = UserDefaults.standard.object(forKey: "feedInterval") as? Int ?? 30 {
        didSet {
            UserDefaults.standard.set(interval, forKey: "feedInterval")
            checkDue()
        }
    }

    /// Opened away from the main thread, since the files can be large.
    private let opening: Task<FeedStore, Never>
    private var searching: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var isActive = false

    init() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Feeds")
        opening = Task.detached { await FeedStore(folder: folder) }
        Task { await update() }
    }

    var isRefreshing: Bool { remaining > 0 }
    var unreadTotal: Int { unread.values.reduce(0, +) }
    func name(of feed: String) -> String { feeds.first { $0.id == feed }?.name ?? "" }

    // MARK: Showing

    private func update() async {
        let store = await opening.value
        feeds = await store.list()
        unread = await store.unread()
        if let feed = query.feed, !feeds.contains(where: { $0.id == feed }) { query.feed = nil }
        entries = await store.find(query)
        isLoaded = true
    }

    private func search(after delay: Double) {
        searching?.cancel()
        searching = Task {
            // Wait for typing to pause.
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            let wanted = query, store = await opening.value
            let found = await store.find(wanted)
            if !Task.isCancelled, wanted == query { entries = found }
        }
    }

    func entry(_ id: String) async -> FeedEntry? { await opening.value.entry(id) }

    // MARK: Reading

    func mark(_ list: [FeedEntry], read: Bool) {
        let ids = Set(list.filter { $0.isRead != read }.map(\.id))
        guard !ids.isEmpty else { return }
        // Shown at once; an entry stays in an unread list until the next look,
        // so the list doesn't jump while you read.
        for index in entries.indices where ids.contains(entries[index].id) { entries[index].isRead = read }
        for entry in list where ids.contains(entry.id) { unread[entry.feed] = max(0, (unread[entry.feed] ?? 0) + (read ? -1 : 1)) }
        Task { await opening.value.mark(ids, read: read) }
    }

    // MARK: Refreshing

    /// Called when the app comes to the front or leaves it.
    func setActive(_ active: Bool) {
        isActive = active
        timer?.cancel()
        guard active else {
            Task { await opening.value.saveNow() }
            return
        }
        timer = Task {
            while !Task.isCancelled {
                checkDue()
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
    }

    /// Looks at the feeds whose time has come.
    func checkDue() {
        guard isActive, interval > 0 else { return }
        Task { await refresh(await opening.value.due(every: interval)) }
    }

    /// Refreshing by hand, which says so when it can't be done.
    func refreshAll() async {
        guard !isRefreshing else { return }
        if await refresh(feeds.map(\.id)) { message = FeedError.offline.errorDescription }
    }

    /// Returns whether it failed because the iPad is offline.
    @discardableResult
    func refresh(_ ids: [String]) async -> Bool {
        // One round at a time.
        guard !ids.isEmpty, !isRefreshing else { return false }
        remaining = ids.count
        var isOffline = false
        let store = await opening.value
        await withTaskGroup(of: Bool.self) { group in
            var waiting = ids[...]
            for _ in 0..<4 { if let id = waiting.popFirst() { group.addTask { await store.refresh(id) == nil } } }
            while let failed = await group.next() {
                remaining -= 1
                if failed { isOffline = true }
                // Without a connection there's no point in trying the rest.
                if !isOffline, let id = waiting.popFirst() { group.addTask { await store.refresh(id) == nil } }
            }
        }
        remaining = 0
        await update()
        return isOffline
    }

    // MARK: Subscriptions

    func add(_ address: String) async throws {
        try await opening.value.add(address)
        await update()
    }

    func rename(_ feed: Feed, to name: String) {
        Task {
            await opening.value.rename(feed.id, to: name)
            await update()
        }
    }

    func remove(_ feed: Feed) {
        Task {
            await opening.value.remove(feed.id)
            await update()
        }
    }

    func importOPML(_ url: URL) async {
        do {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let items = try OPML.parse(try Data(contentsOf: url))
            let known = Set(feeds.map(\.id))
            let count = await opening.value.add(items)
            await update()
            message = count == 0 ? "You already follow all the feeds in this file."
                : count == 1 ? "1 feed was added." : "\(count) feeds were added." + (items.count > count ? " The others were already there or have no usable address." : "")
            await refresh(feeds.map(\.id).filter { !known.contains($0) })
        } catch {
            message = error.localizedDescription
        }
    }

    /// Writes the file to share, and says where it is.
    func exportOPML() async -> URL? {
        guard !feeds.isEmpty else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Riot Reader feeds.opml")
        do {
            try await opening.value.export().write(to: file, options: .atomic)
            return file
        } catch {
            return nil
        }
    }

    func measure() async { size = await opening.value.size() }
}
