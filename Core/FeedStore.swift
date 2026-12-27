import Foundation

/// A feed you follow.
struct Feed: Codable, Hashable, Identifiable, Sendable {
    let id: String
    var address: URL
    /// What the feed calls itself.
    var title: String
    /// What you call it, if you renamed it.
    var ownTitle: String?
    var site: String?
    var folder: String?
    var tag: String?
    var modified: String?
    var pause: Int?
    var checked: Date?
    var problem: String?
    /// Failures in a row, to ask less and less often.
    var failures = 0
    /// The site asked not to be bothered before this.
    var notBefore: Date?

    var name: String { ownTitle ?? (title.isEmpty ? address.host ?? address.absoluteString : title) }

    /// Whether it's time to look again without being told to.
    func isDue(every minutes: Int, now: Date = Date()) -> Bool {
        if let notBefore, notBefore > now { return false }
        guard let checked else { return true }
        // Feeds that keep failing get longer pauses, up to a day.
        let wait = max(minutes, min(1440, pause ?? 0)) << min(4, failures)
        return now.timeIntervalSince(checked) >= Double(min(1440, wait)) * 60 || checked > now
    }
}

struct FeedEntry: Codable, Hashable, Identifiable, Sendable {
    let feed: String
    let key: String
    var title: String
    var link: String?
    var date: Date?
    /// When it first appeared here.
    var found: Date
    var author: String?
    var summary: String
    /// A magnet, or the address of a torrent file.
    var torrent: String?
    var isRead = false

    var id: String { feed + "|" + key }
    /// For sorting. Missing dates and dates in the future use the day it was found.
    var day: Date {
        guard let date, date <= found.addingTimeInterval(86_400) else { return found }
        return date
    }
}

/// Everything kept about one feed's entries.
struct FeedBox: Codable, Equatable, Sendable {
    static let limit = 1000
    /// How long a dropped entry is remembered after it last appeared.
    private static let memory: TimeInterval = 180 * 86_400

    var entries: [FeedEntry] = []
    /// Entries that were dropped to save space, so they don't return as new.
    var dropped: [String: Date] = [:]

    /// Adds what's new and updates what changed. Read marks stay as they are.
    /// Returns how many entries are new.
    @discardableResult
    mutating func merge(_ items: [FeedDocument.Item], feed: String, now: Date = Date()) -> Int {
        var places = Dictionary(entries.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { a, _ in a })
        var new = 0
        for item in items {
            if let place = places[item.key] {
                entries[place].title = item.title
                entries[place].link = item.link
                entries[place].date = item.date ?? entries[place].date
                entries[place].author = item.author
                entries[place].summary = item.summary
                entries[place].torrent = item.torrent
            } else if dropped[item.key] != nil {
                dropped[item.key] = now
            } else {
                places[item.key] = entries.count
                entries.append(FeedEntry(feed: feed, key: item.key, title: item.title, link: item.link, date: item.date, found: now,
                                         author: item.author, summary: item.summary, torrent: item.torrent))
                new += 1
            }
        }
        dropped = dropped.filter { now.timeIntervalSince($0.value) < Self.memory }
        if entries.count > Self.limit {
            entries.sort { ($0.day, $0.key) > ($1.day, $1.key) }
            for entry in entries[Self.limit...] { dropped[entry.key] = now }
            entries.removeLast(entries.count - Self.limit)
        }
        return new
    }
}

/// What to show in Discovery.
struct FeedQuery: Equatable, Sendable {
    enum Sort: String, CaseIterable, Sendable { case newest = "Newest first", oldest = "Oldest first", feed = "By feed" }
    enum Period: String, CaseIterable, Sendable { case any = "Any time", day = "Last 24 hours", week = "Last 7 days", month = "Last 30 days"
        var days: Double? {
            switch self {
            case .any: return nil
            case .day: return 1
            case .week: return 7
            case .month: return 30
            }
        }
    }

    var text = ""
    var feed: String?
    var period = Period.any
    var unreadOnly = false
    var sort = Sort.newest

    /// - Parameter names: the feeds' names, by ID; they are searched too.
    func run(on entries: [FeedEntry], names: [String: String], now: Date = Date()) -> [FeedEntry] {
        let words = Self.fold(text).split(separator: " ").map { Array($0.utf8) }
        let start = period.days.map { now.addingTimeInterval(-$0 * 86_400) }
        let folded = names.mapValues(Self.fold)
        let found = entries.filter { entry in
            if let feed, entry.feed != feed { return false }
            if unreadOnly, entry.isRead { return false }
            if let start, entry.day < start { return false }
            guard !words.isEmpty else { return true }
            var text = Self.fold(entry.title + " " + (entry.author ?? "") + " " + entry.summary) + " " + (folded[entry.feed] ?? "")
            return words.allSatisfy { Self.contains(&text, $0) }
        }
        switch sort {
        case .newest: return found.sorted { ($0.day, $0.id) > ($1.day, $1.id) }
        case .oldest: return found.sorted { ($0.day, $0.id) < ($1.day, $1.id) }
        case .feed:
            return found.sorted {
                let a = folded[$0.feed] ?? "", b = folded[$1.feed] ?? ""
                return a != b ? a < b : $0.feed != $1.feed ? $0.feed < $1.feed : ($0.day, $0.id) > ($1.day, $1.id)
            }
        }
    }

    /// Compares bytes, which is many times faster in long lists.
    private static func contains(_ text: inout String, _ word: [UInt8]) -> Bool {
        text.withUTF8 { memmem($0.baseAddress!, $0.count, word, word.count) != nil }
    }

    /// So "pokemon" finds "Pokémon".
    static func fold(_ text: String) -> String {
        // Without accents there's a much quicker way.
        if text.utf8.allSatisfy({ $0 < 128 }) { return text.lowercased() }
        return text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}

/// Keeps feeds and entries on disk, and refreshes them. One file lists the
/// feeds; each feed has a file for its entries.
actor FeedStore {
    private let folder: URL
    private var feeds: [Feed] = []
    private var boxes: [String: FeedBox] = [:]
    private var unsaved: Set<String> = []
    private var loading: Set<String> = []
    private var saving: Task<Void, Never>?

    /// Asynchronous so that the files are read away from the main thread.
    init(folder: URL) async {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let list = folder.appendingPathComponent("feeds.json")
        if let data = try? Data(contentsOf: list) {
            if let saved = try? JSONDecoder().decode([Feed].self, from: data) {
                feeds = saved
            } else {
                // Set aside what this version can't read instead of overwriting it.
                let backup = folder.appendingPathComponent("feeds.unreadable.json")
                try? FileManager.default.removeItem(at: backup)
                try? FileManager.default.moveItem(at: list, to: backup)
            }
        }
        for feed in feeds {
            boxes[feed.id] = (try? Data(contentsOf: Self.file(feed.id, in: folder))).flatMap { try? JSONDecoder().decode(FeedBox.self, from: $0) }
        }
    }

    private static func file(_ id: String, in folder: URL) -> URL { folder.appendingPathComponent("entries-\(id).json") }

    // MARK: Reading

    func list() -> [Feed] { feeds.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }

    func unread() -> [String: Int] { boxes.mapValues { $0.entries.reduce(0) { $0 + ($1.isRead ? 0 : 1) } } }

    func entry(_ id: String) -> FeedEntry? {
        guard let feed = feeds.first(where: { id.hasPrefix($0.id + "|") }) else { return nil }
        return boxes[feed.id]?.entries.first { $0.id == id }
    }

    /// Runs off the main thread, since there can be many entries.
    func find(_ query: FeedQuery) -> [FeedEntry] {
        let wanted = query.feed.map { [boxes[$0]].compactMap { $0 } } ?? Array(boxes.values)
        return query.run(on: wanted.flatMap(\.entries), names: Dictionary(uniqueKeysWithValues: feeds.map { ($0.id, $0.name) }))
    }

    // MARK: Subscriptions

    private static func same(_ address: URL) -> String {
        var text = address.absoluteString.lowercased()
        for prefix in ["https://", "http://", "www."] where text.hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)) }
        return text.hasSuffix("/") ? String(text.dropLast()) : text
    }

    private func follows(_ address: URL) -> Bool { feeds.contains { Self.same($0.address) == Self.same(address) } }

    /// Follows a feed, or the feed of a web page, after checking that it's there.
    @discardableResult
    func add(_ text: String) async throws -> Feed {
        guard var address = FeedFetcher.address(text) else { throw FeedError.badAddress }
        guard !follows(address) else { throw FeedError.alreadyAdded }
        var reply = try await FeedFetcher.load(address)
        var document: FeedDocument
        do {
            document = try FeedParser.parse(reply.data ?? Data(), address: reply.address, charset: reply.charset)
        } catch FeedError.notFeed {
            guard let link = FeedFetcher.link(inPage: reply.data ?? Data(), at: reply.address) else { throw FeedError.notFeed }
            guard !follows(link) else { throw FeedError.alreadyAdded }
            address = link
            reply = try await FeedFetcher.load(link)
            document = try FeedParser.parse(reply.data ?? Data(), address: reply.address, charset: reply.charset)
        }
        if reply.isMoved { address = reply.address }
        // It may have been added while this was loading.
        guard !follows(address) else { throw FeedError.alreadyAdded }
        var feed = Feed(id: UUID().uuidString, address: address, title: document.title ?? "")
        feed.site = document.site
        feed.pause = document.pause
        feed.tag = reply.tag
        feed.modified = reply.modified
        feed.checked = Date()
        var box = FeedBox()
        box.merge(document.items, feed: feed.id)
        feeds.append(feed)
        boxes[feed.id] = box
        unsaved.insert(feed.id)
        saveNow()
        return feed
    }

    /// Adds subscriptions from another reader. Returns how many are new.
    func add(_ items: [OPML.Item]) -> Int {
        var count = 0
        for item in items.prefix(1000) {
            guard let address = FeedFetcher.address(item.address), !follows(address) else { continue }
            var feed = Feed(id: UUID().uuidString, address: address, title: item.title)
            feed.site = item.site
            feed.folder = item.folder
            feeds.append(feed)
            count += 1
        }
        if count > 0 { saveNow() }
        return count
    }

    func export() -> Data {
        OPML.write(list().map { .init(title: $0.name, address: $0.address.absoluteString, site: $0.site, folder: $0.folder) })
    }

    func rename(_ id: String, to name: String) {
        guard let index = feeds.firstIndex(where: { $0.id == id }) else { return }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        feeds[index].ownTitle = name.isEmpty || name == feeds[index].title ? nil : name
        saveNow()
    }

    func remove(_ id: String) {
        feeds.removeAll { $0.id == id }
        boxes[id] = nil
        unsaved.remove(id)
        try? FileManager.default.removeItem(at: Self.file(id, in: folder))
        saveNow()
    }

    // MARK: Read marks

    func mark(_ ids: Set<String>, read: Bool) {
        for feed in feeds {
            guard var box = boxes[feed.id] else { continue }
            var changed = false
            for index in box.entries.indices where box.entries[index].isRead != read && ids.contains(box.entries[index].id) {
                box.entries[index].isRead = read
                changed = true
            }
            if changed {
                boxes[feed.id] = box
                unsaved.insert(feed.id)
            }
        }
        saveSoon()
    }

    // MARK: Refreshing

    func due(every minutes: Int) -> [String] { feeds.filter { $0.isDue(every: minutes) }.map(\.id) }

    /// Looks for new entries in one feed. Returns how many there are, or nil
    /// when the iPad is offline, which isn't the feed's fault.
    @discardableResult
    func refresh(_ id: String) async -> Int? {
        guard let feed = feeds.first(where: { $0.id == id }), loading.insert(id).inserted else { return 0 }
        defer { loading.remove(id) }
        // Even by hand, a site that asked for a pause gets it.
        if let notBefore = feed.notBefore, notBefore > Date() { return 0 }
        var new = 0
        do {
            let reply = try await FeedFetcher.load(feed.address, tag: feed.tag, modified: feed.modified)
            let document = try reply.data.map { try FeedParser.parse($0, address: reply.address, charset: reply.charset) }
            // It may have been removed or renamed while this was loading.
            guard let index = feeds.firstIndex(where: { $0.id == id }) else { return 0 }
            if let document {
                var box = boxes[id] ?? FeedBox()
                let old = box
                new = box.merge(document.items, feed: id)
                if box != old {
                    boxes[id] = box
                    unsaved.insert(id)
                }
                if let title = document.title, !title.isEmpty { feeds[index].title = title }
                feeds[index].site = document.site ?? feeds[index].site
                feeds[index].pause = document.pause
                feeds[index].tag = reply.tag
                feeds[index].modified = reply.modified
            }
            if reply.isMoved, !feeds.contains(where: { $0.id != id && Self.same($0.address) == Self.same(reply.address) }) {
                feeds[index].address = reply.address
            }
            feeds[index].problem = nil
            feeds[index].failures = 0
            feeds[index].notBefore = nil
            feeds[index].checked = Date()
        } catch is CancellationError {
            return 0
        } catch FeedError.offline {
            return nil
        } catch {
            guard let index = feeds.firstIndex(where: { $0.id == id }) else { return 0 }
            feeds[index].problem = error.localizedDescription
            feeds[index].failures += 1
            feeds[index].checked = Date()
            if case FeedError.busy(let seconds)? = error as? FeedError { feeds[index].notBefore = Date().addingTimeInterval(Double(seconds ?? 900)) }
        }
        saveSoon()
        return new
    }

    // MARK: Saving

    /// Waits a moment, so that many small changes are written once.
    private func saveSoon() {
        guard saving == nil else { return }
        saving = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            saveNow()
        }
    }

    func saveNow() {
        saving?.cancel()
        saving = nil
        try? JSONEncoder().encode(feeds).write(to: folder.appendingPathComponent("feeds.json"), options: .atomic)
        for id in unsaved { try? JSONEncoder().encode(boxes[id]).write(to: Self.file(id, in: folder), options: .atomic) }
        unsaved = []
    }

    /// Bytes on disk.
    func size() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
    }
}
