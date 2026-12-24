import Foundation

/// One book going on sale: a comic issue or a manga volume.
struct Release: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case comic, manga }

    let id: String
    let kind: Kind
    /// Identifies the series, for tracking: "manga:Blue Lock" or "comic:1234".
    let seriesID: String
    let series: String
    /// "Vol. 38" or "#12".
    let number: String
    let day: Day
    var publisher: String?
    var isPrint = true
    var isDigital = false
    /// Places to look for a cover, best first.
    var covers: [URL] = []
    var link: URL?
    /// Set when the day is only a guess, such as an old cover date. Optional so
    /// that lists saved by version 1.5 still load.
    var isUndated: Bool?

    var title: String { number.isEmpty ? series : "\(series) \(number)" }

    var detail: String {
        let format = kind == .comic ? nil : isPrint && isDigital ? "Print and digital" : isPrint ? "Print" : "Digital"
        return [publisher, format].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A series whose releases you follow, or could follow.
struct ReleaseSeries: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let kind: Release.Kind
    let name: String
    var detail: String
    var next: Release?

    /// The number Metron knows a comic by.
    var metronID: Int? { kind == .comic ? Int(id.dropFirst("comic:".count)) : nil }
}

// MARK: Dates

extension Day {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }()

    private var instant: Date { Self.calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) ?? Date() }

    /// Reads "2027-01-12".
    init?(iso text: String) {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }

    static var today: Day { Day(Date()) }

    var iso: String {
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        return "\(year)-\(two(month))-\(two(day))"
    }

    func adding(days: Int) -> Day {
        Day(Self.calendar.date(byAdding: .day, value: days, to: instant) ?? instant, calendar: Self.calendar)
    }

    func adding(months: Int) -> Day {
        let index = year * 12 + month - 1 + months
        return Day(year: index / 12, month: index % 12 + 1, day: 1)
    }

    /// Monday is 0.
    var weekday: Int { (Self.calendar.component(.weekday, from: instant) + 5) % 7 }
    var startOfWeek: Day { adding(days: -weekday) }

    /// The month as rows of a wall calendar, Monday first, with nil around it.
    var monthGrid: [Day?] {
        let first = Day(year: year, month: month, day: 1)
        let count = Self.calendar.range(of: .day, in: .month, for: first.instant)?.count ?? 30
        let cells = Array(repeating: nil, count: first.weekday) + (0..<count).map { Optional(first.adding(days: $0)) }
        return cells + Array(repeating: nil, count: (7 - cells.count % 7) % 7)
    }
}

// MARK: Manga

/// English manga volumes, from the open calendar at mangarelease.github.io.
struct MangaCatalog: Sendable {
    let releases: [Release]
    private let bySeries: [String: [Release]]

    init(releases: [Release]) {
        self.releases = releases.sorted { ($0.day, $0.title) < ($1.day, $1.title) }
        bySeries = Dictionary(grouping: self.releases, by: \.seriesID)
    }

    /// Rows are lists, not objects: series, link, publisher, title, volume,
    /// format (1 print, 2 digital, 3 both), ISBN, date.
    private struct File: Decodable {
        struct Row: Decodable {
            let link: String, publisher: Int, title: String, volume: String, format: Int, isbn: String, date: String

            init(from decoder: Decoder) throws {
                var list = try decoder.unkeyedContainer()
                _ = try list.decode(Int.self)
                link = try list.decode(String.self)
                publisher = try list.decode(Int.self)
                // Some titles arrive with stray escapes, as in "Ace\\'s Story".
                title = try list.decode(String.self).replacingOccurrences(of: "\\'", with: "'")
                volume = try list.decode(String.self)
                format = try list.decode(Int.self)
                isbn = try list.decodeIfPresent(String.self) ?? ""
                date = try list.decode(String.self)
            }
        }

        /// Skips a row it can't read rather than losing the whole calendar.
        struct Lenient: Decodable {
            let row: Row?
            init(from decoder: Decoder) throws { row = try? Row(from: decoder) }
        }

        let publishers: [String]
        let data: [Lenient]
    }

    init(json: Data) throws {
        let file = try JSONDecoder().decode(File.self, from: json)
        var merged: [String: Release] = [:]
        for row in file.data.compactMap(\.row) {
            guard let day = Day(iso: row.date), !row.title.isEmpty else { continue }
            // Print and digital are often separate rows for the same day.
            let id = "manga|\(row.title)|\(row.volume)|\(row.date)"
            if var known = merged[id] {
                known.isPrint = known.isPrint || row.format != 2
                known.isDigital = known.isDigital || row.format != 1
                if row.format != 2 { known.covers = Self.covers(row.isbn) + known.covers }
                merged[id] = known
                continue
            }
            merged[id] = Release(id: id, kind: .manga, seriesID: "manga:\(row.title)", series: row.title,
                                 number: row.volume.isEmpty ? "" : "Vol. \(row.volume)", day: day,
                                 publisher: file.publishers.indices.contains(row.publisher) ? file.publishers[row.publisher] : nil,
                                 isPrint: row.format != 2, isDigital: row.format != 1,
                                 covers: Self.covers(row.isbn), link: URL(string: row.link))
        }
        guard !merged.isEmpty else { throw ReleaseError.badData }
        self.init(releases: Array(merged.values))
    }

    private static func covers(_ isbn: String) -> [URL] {
        let digits = isbn.filter(\.isNumber)
        guard digits.count == 13 else { return [] }
        return ["https://images.penguinrandomhouse.com/cover/\(digits)",
                "https://covers.openlibrary.org/b/isbn/\(digits)-L.jpg?default=false"].compactMap { URL(string: $0) }
    }

    func releases(of seriesID: String) -> [Release] { bySeries[seriesID] ?? [] }

    func releases(from start: Day, to end: Day) -> [Release] { releases.filter { $0.day >= start && $0.day <= end } }

    /// Series whose names contain every word, closest names first.
    func search(_ text: String, today: Day = .today) -> [ReleaseSeries] {
        let query = ComicName.key(text)
        let words = query.split(separator: " ")
        guard !words.isEmpty else { return [] }
        func rank(_ key: String) -> Int { key == query ? 0 : key.hasPrefix(query) ? 1 : 2 }
        return bySeries.values.compactMap { list -> (rank: Int, isDone: Bool, series: ReleaseSeries)? in
            guard let newest = list.last else { return nil }
            let key = ComicName.key(newest.series)
            guard words.allSatisfy(key.contains) else { return nil }
            let next = list.first { $0.day >= today }
            return (rank(key), next == nil,
                    ReleaseSeries(id: newest.seriesID, kind: .manga, name: newest.series, detail: newest.publisher ?? "", next: next))
        }
        .sorted { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            if a.isDone != b.isDone { return b.isDone }
            return a.series.name.count == b.series.name.count ? a.series.name < b.series.name : a.series.name.count < b.series.name.count
        }
        .prefix(60).map(\.series)
    }
}

enum ReleaseError: LocalizedError, Equatable {
    case badToken, unreachable, busy, badData
    case server(Int)

    var errorDescription: String? {
        switch self {
        case .badToken: return "Metron didn't accept the API token. Create a new one on your Metron account page."
        case .unreachable: return "Can't reach the release calendar. Check your internet connection."
        case .busy: return "Metron's request limit was reached. It resets within a day at most."
        case .badData: return "The release calendar sent something unexpected. Try again later."
        case .server(let code): return "The release calendar returned an error (\(code))."
        }
    }
}
