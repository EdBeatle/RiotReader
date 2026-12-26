import Foundation

/// A calendar date without a time, so a finish date stays the same day when
/// the iPad changes time zone.
struct Day: Codable, Hashable, Comparable, Sendable {
    var year: Int
    var month: Int
    var day: Int

    init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    init(_ date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year ?? 2000, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    /// Noon, so that no time zone rule can push it into a neighbouring day.
    var date: Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: month, day: day, hour: 12)) ?? Date()
    }

    static func < (a: Day, b: Day) -> Bool { (a.year, a.month, a.day) < (b.year, b.month, b.day) }
}

/// Something on a shelf, with enough saved to show it without a connection.
enum SavedItem: Codable, Hashable, Identifiable, Sendable {
    case series(Series)
    case book(Book)

    var id: String {
        switch self {
        case .series(let series): return "series-\(series.id)"
        case .book(let book): return "book-\(book.id)"
        }
    }
}

struct FinishedComic: Codable, Hashable, Identifiable, Sendable {
    var book: Book
    var day: Day
    var id: String { book.id }
}

/// Favorites, the reading list and finish dates. These live only on the iPad.
struct ShelfData: Codable, Equatable, Sendable {
    var favorites: [SavedItem] = []
    var readingList: [SavedItem] = []
    var finished: [String: FinishedComic] = [:]
    /// Finished comics whose files were deleted, so Stats still counts them.
    /// Optional so that files saved by older versions still load.
    var past: [String: Book]?

    /// Updates the shelves after files were deleted from the iPad.
    mutating func deleted(_ books: [Book]) {
        let ids = Set(books.map { "book-\($0.id)" })
        readingList.removeAll { ids.contains($0.id) }
        for book in books where book.readProgress?.completed == true { past = (past ?? [:]).merging([book.id: book]) { _, new in new } }
    }

    static func toggle(_ item: SavedItem, in list: inout [SavedItem]) {
        if let index = list.firstIndex(where: { $0.id == item.id }) {
            list.remove(at: index)
        } else {
            list.append(item)
        }
    }

    /// Refreshes saved copies with what Komga says now, keeping the order.
    mutating func update(with fresh: [SavedItem]) {
        let byID = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        favorites = favorites.map { byID[$0.id] ?? $0 }
        readingList = readingList.map { byID[$0.id] ?? $0 }
    }
}

struct YearStats: Equatable, Sendable {
    var comics = 0
    var pages = 0
    /// Comics finished in each month, January first.
    var months = [Int](repeating: 0, count: 12)

    init(year: Int, finished: [FinishedComic]) {
        for comic in finished where comic.day.year == year {
            comics += 1
            pages += comic.book.media.pagesCount
            if (1...12).contains(comic.day.month) { months[comic.day.month - 1] += 1 }
        }
    }
}

/// Reads and writes the shelves file.
struct ShelfFile: Sendable {
    let url: URL

    func load() -> ShelfData {
        guard let data = try? Data(contentsOf: url) else { return ShelfData() }
        if let shelves = try? JSONDecoder().decode(ShelfData.self, from: data) { return shelves }
        // Never overwrite a file this version can't read; set it aside instead.
        let backup = url.deletingPathExtension().appendingPathExtension("unreadable.json")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.moveItem(at: url, to: backup)
        return ShelfData()
    }

    func save(_ shelves: ShelfData) {
        try? JSONEncoder().encode(shelves).write(to: url, options: .atomic)
    }
}
