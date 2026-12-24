import Foundation

/// Saves reading progress and read marks on the device first, then sends them
/// to Komga. Whatever can't be sent (offline, app closed) waits its turn.
actor ProgressSync {
    struct Entry: Codable, Equatable, Sendable {
        var page: Int
        var completed: Bool
        var date: Date
        /// Set when the item was marked as unread.
        var unread: Bool?
    }

    private static let seriesPrefix = "series:"
    private let file: URL
    /// Keyed by book ID, or by series ID with a prefix.
    private var pending: [String: Entry]

    init(file: URL) {
        self.file = file
        let saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) }
        pending = saved ?? [:]
    }

    func entry(for book: String) -> Entry? { pending[book] }
    var waiting: Int { pending.count }

    /// A book as it will be once everything waiting has been sent.
    func current(_ book: Book) -> Book {
        guard let entry = [pending[book.id], pending[Self.seriesPrefix + book.seriesId]].compactMap({ $0 }).max(by: { $0.date < $1.date })
        else { return book }
        var book = book
        let page = entry.completed ? max(1, book.media.pagesCount) : entry.page
        book.readProgress = entry.unread == true ? nil : ReadProgress(page: page, completed: entry.completed, lastModified: nil)
        return book
    }

    func record(book: String, page: Int, completed: Bool, date: Date = Date()) {
        pending[book] = Entry(page: page, completed: completed, date: date)
        save()
    }

    func markUnread(book: String, date: Date = Date()) {
        pending[book] = Entry(page: 0, completed: false, date: date, unread: true)
        save()
    }

    func mark(series: String, read: Bool, date: Date = Date()) {
        pending[Self.seriesPrefix + series] = Entry(page: 0, completed: read, date: date, unread: !read)
        save()
    }

    /// - Parameter checkServer: skip entries for books that were read on
    ///   another device since. Not needed for the book being read right now.
    func flush(using client: KomgaClient, checkServer: Bool = true) async {
        // Oldest first, so "series read, then one book unread" ends up right.
        var queue = pending.sorted { $0.value.date < $1.value.date }
        if checkServer {
            // Compare everything before sending anything, because sending a
            // series mark changes the dates of its books on the server.
            var outdated: Set<String> = []
            for (key, entry) in queue where !key.hasPrefix(Self.seriesPrefix) {
                do {
                    if let changed = try await client.book(key).readProgress?.lastModified.flatMap(Self.date(from:)),
                       changed > entry.date {
                        outdated.insert(key)
                        finish(key, entry)
                    }
                } catch KomgaError.notFound {
                    outdated.insert(key)
                    finish(key, entry)     // the book is gone from the server
                } catch {
                    return
                }
            }
            queue.removeAll { outdated.contains($0.key) }
        }
        for (key, entry) in queue {
            do {
                try await send(key, entry, client)
                finish(key, entry)
            } catch KomgaError.notFound {
                finish(key, entry)
            } catch KomgaError.server(400) {
                finish(key, entry)         // the file changed and the page no longer exists
            } catch {
                return
            }
        }
    }

    private func send(_ key: String, _ entry: Entry, _ client: KomgaClient) async throws {
        if key.hasPrefix(Self.seriesPrefix) {
            try await client.setSeriesRead(String(key.dropFirst(Self.seriesPrefix.count)), read: entry.unread != true)
        } else if entry.unread == true {
            try await client.clearProgress(book: key)
        } else {
            try await client.setProgress(book: key, page: entry.page, completed: entry.completed)
        }
    }

    /// Only clears the entry that was sent; a newer page turn stays queued.
    private func finish(_ key: String, _ sent: Entry) {
        if pending[key] == sent {
            pending[key] = nil
            save()
        }
    }

    private func save() {
        try? JSONEncoder().encode(pending).write(to: file, options: .atomic)
    }

    static func date(from text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}
