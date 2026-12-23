import Foundation

/// Saves reading progress on the device first, then sends it to Komga. Whatever
/// can't be sent (offline, app closed) waits for the next chance.
actor ProgressSync {
    struct Entry: Codable, Equatable, Sendable {
        var page: Int
        var completed: Bool
        var date: Date
    }

    private let file: URL
    private var pending: [String: Entry]

    init(file: URL) {
        self.file = file
        let saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) }
        pending = saved ?? [:]
    }

    func entry(for book: String) -> Entry? { pending[book] }
    var waiting: Int { pending.count }

    func record(book: String, page: Int, completed: Bool, date: Date = Date()) {
        pending[book] = Entry(page: page, completed: completed, date: date)
        save()
    }

    func discard(book: String) {
        pending[book] = nil
        save()
    }

    /// - Parameter checkServer: skip entries that were read further on another
    ///   device since. Not needed for the book being read right now.
    func flush(using client: KomgaClient, checkServer: Bool = true) async {
        for (book, entry) in pending {
            do {
                if checkServer, let theirs = try await client.book(book).readProgress,
                   let changed = theirs.lastModified.flatMap(Self.date(from:)), changed > entry.date {
                    finish(book, entry)
                    continue
                }
                try await client.setProgress(book: book, page: entry.page, completed: entry.completed)
                finish(book, entry)
            } catch KomgaError.notFound {
                finish(book, entry)        // the book is gone from the server
            } catch KomgaError.server(400) {
                finish(book, entry)        // the file changed and the page no longer exists
            } catch {
                return
            }
        }
    }

    /// Only clears the entry that was sent; a newer page turn stays queued.
    private func finish(_ book: String, _ sent: Entry) {
        if pending[book] == sent {
            pending[book] = nil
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
