import Foundation

/// One issue or volume of a series you track, whether or not you have it.
struct TrackedEntry: Identifiable, Hashable, Sendable {
    let id: String
    let seriesID: String
    /// The bare number, such as "38"; empty for a one-off.
    let number: String
    /// "Vol. 38" or "#12".
    let label: String
    /// When it came or comes out, where that's known.
    var day: Day?
    var isOut: Bool
    var release: Release?
    /// The same comic in Komga, on the iPad or in the cloud.
    var copies: [Book] = []
    /// Marked as read by hand, for comics read elsewhere.
    var isMarked = false

    var isRead: Bool { isMarked || copies.contains { $0.readProgress?.completed == true } }
    /// The copy to open: the one being read, else any.
    var copy: Book? { copies.first { $0.readProgress?.completed == false } ?? copies.first }
    var isStarted: Bool { !isRead && copies.contains { $0.readProgress != nil } }
}

/// How far you are in a tracked series.
struct TrackedProgress: Identifiable, Hashable, Sendable {
    enum State: Int, CaseIterable, Sendable { case reading, notStarted, caughtUp }

    let series: ReleaseSeries
    let entries: [TrackedEntry]

    var id: String { series.id }
    var out: [TrackedEntry] { entries.filter(\.isOut) }
    var read: Int { entries.filter { $0.isOut && $0.isRead }.count }
    var fraction: Double { out.isEmpty ? 0 : Double(read) / Double(out.count) }

    /// What to read now: the one in progress, else the first unread one after
    /// the last you finished, else the first unread one.
    var next: TrackedEntry? {
        let out = self.out
        if let started = out.first(where: \.isStarted) { return started }
        let after = out.lastIndex(where: \.isRead).map { $0 + 1 } ?? 0
        return out[after...].first ?? out.first { !$0.isRead }
    }

    var upcoming: TrackedEntry? { entries.first { !$0.isOut && $0.day != nil } }

    var state: State {
        if !out.isEmpty, read == out.count { return .caughtUp }
        return read > 0 || out.contains(where: \.isStarted) ? .reading : .notStarted
    }
}

/// What the app remembers about tracked series besides the series themselves.
struct TrackedNotes: Codable, Equatable, Sendable {
    /// Entries marked as read by hand, by their IDs.
    var marked: Set<String> = []
    /// Comics chosen by hand for a tracked series: "komga:ID" or "local:name".
    var links: [String: Set<String>] = [:]
    /// The last known copies on Komga, to show progress without a connection.
    var komga: [String: [Book]] = [:]

    static func load(_ url: URL) -> TrackedNotes {
        guard let data = try? Data(contentsOf: url) else { return TrackedNotes() }
        if let notes = try? JSONDecoder().decode(TrackedNotes.self, from: data) { return notes }
        // Set aside a file this version can't read instead of overwriting it.
        let backup = url.deletingPathExtension().appendingPathExtension("unreadable.json")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.moveItem(at: url, to: backup)
        return TrackedNotes()
    }

    func save(_ url: URL) { try? JSONEncoder().encode(self).write(to: url, options: .atomic) }
}

/// Recognises the comics you have as issues or volumes of a tracked series.
enum TrackedMatch {
    /// Words that make "Name (Such Edition)" a different book from "Name".
    private static let editions = ["edition", "omnibus", "deluxe", "collector", "box", "3-in-1", "2-in-1"]

    /// Deluxe editions and the like, which number their volumes differently.
    static func isEdition(_ name: String) -> Bool { editions.contains(where: name.lowercased().contains) }

    /// "Blue Lock (2022-) (Digital)" and "Blue Lock" are the same series;
    /// "One Piece (Omnibus Edition)" and "One Piece" are not.
    static func key(_ name: String) -> String {
        var kept = "", group = "", closing: Character?
        for character in name {
            if let end = closing {
                if character == end {
                    if editions.contains(where: group.lowercased().contains) { kept += " \(group) " }
                    closing = nil
                    group = ""
                } else {
                    group.append(character)
                }
            } else if character == "(" {
                closing = ")"
            } else if character == "[" {
                closing = "]"
            } else {
                kept.append(character)
            }
        }
        return ComicName.key(kept)
    }

    /// The years in brackets: "Batman (2016)" gives 2016.
    static func years(_ text: String) -> [Int] {
        text.matches(of: #/[\(\[](\d{4})(?:\s*-\s*(?:\d{4})?)?[\)\]]/#).compactMap { Int($0.1) }.filter { (1900...2100).contains($0) }
    }

    static func matches(_ series: Series, _ tracked: ReleaseSeries) -> Bool {
        guard key(series.title) == key(tracked.name) || key(series.name) == key(tracked.name) else { return false }
        guard tracked.kind == .comic, let start = years(tracked.name).first else { return true }
        let known = years(series.title) + years(series.name)
        return known.isEmpty || known.contains(start)
    }

    /// "012" and "#12" are the same number.
    static func number(_ text: String) -> String {
        var bare = text.lowercased().replacingOccurrences(of: "vol. ", with: "").replacingOccurrences(of: "#", with: "")
            .trimmingCharacters(in: .whitespaces)
        if bare.hasPrefix("v") { bare.removeFirst() }
        while bare.count > 1, bare.first == "0", bare.dropFirst().first?.isNumber == true { bare.removeFirst() }
        return bare
    }

    /// The number of a book and whether its name says it is a volume or an issue.
    static func numbering(of book: Book) -> (text: String, isVolume: Bool, isIssue: Bool)? {
        let name = ComicName(file: book.name, folder: book.seriesTitle ?? book.name)
        if let found = name.number {
            let isChapter = book.name.contains(#/(?:^|[\s_\-])(?:c|ch\.?|chapter)[\s_]*\d/#.ignoresCase())
            return (number(found), found.hasPrefix("v"), isChapter)
        }
        return book.metadata.number.map { (number($0), $0.hasPrefix("v"), false) }
    }

    static func entries(for series: ReleaseSeries, releases: [Release], books: [Book], isLinked: Bool = false,
                        marked: Set<String> = [], today: Day = .today) -> [TrackedEntry] {
        var found: [String: TrackedEntry] = [:]
        func label(_ number: String) -> String {
            number.isEmpty ? "One volume" : series.kind == .manga ? "Vol. \(number)" : "#\(number)"
        }
        func entry(_ number: String) -> TrackedEntry {
            TrackedEntry(id: "\(series.id)|\(number)", seriesID: series.id, number: number, label: label(number), isOut: true)
        }

        for release in releases.sorted(by: { $0.day < $1.day }) {
            let number = number(release.number)
            // Some have a placeholder instead of a date, such as the year 1.
            let isDated = release.isUndated != true && release.day.year > 1900
            var item = found[number] ?? entry(number)
            // The first date counts when print and digital differ.
            if item.release == nil || (item.day == nil && isDated) {
                item.release = release
                item.day = isDated ? release.day : nil
                item.isOut = release.day <= today
            }
            found[number] = item
        }
        let numbers = found.keys.compactMap(Int.init)
        let highest = numbers.max()
        let start = years(series.name).first

        for book in books {
            guard let own = numbering(of: book) else {
                if found.count == 1, let only = found[""] { found[""] = with(only, book) }
                continue
            }
            if !isLinked {
                // Collections aren't issues, and chapters aren't volumes.
                if series.kind == .comic ? own.isVolume : own.isIssue { continue }
                if series.kind == .comic, let start {
                    let named = years(book.seriesTitle ?? "")
                    if !named.isEmpty && !named.contains(start) { continue }
                    var known = years(book.name)
                    if let year = book.metadata.releaseDate.flatMap({ Int($0.prefix(4)) }) { known.append(year) }
                    let year = found[own.text]?.release?.day.year
                    let fits = known.isEmpty || known.contains(start) || known.contains { abs($0 - (year ?? -10)) <= 1 }
                    if !fits { continue }
                }
            }
            if let item = found[own.text] {
                found[own.text] = with(item, book)
            } else if series.kind == .comic && !isLinked && !releases.isEmpty {
                continue        // Metron lists every issue, so this is from another series
            } else if let value = Double(own.text), value > Double((highest ?? 400) + 5) {
                continue        // a chapter number, far beyond any volume
            } else {
                found[own.text] = with(entry(own.text), book)
            }
        }

        // The manga calendar misses most older volumes; fill them in.
        if series.kind == .manga, let last = found.keys.compactMap(Int.init).max(), last > 1 {
            let lastOut = found.values.filter(\.isOut).compactMap { Int($0.number) }.max() ?? 0
            for number in 1..<last where found["\(number)"] == nil {
                var item = entry("\(number)")
                item.isOut = number < lastOut
                found["\(number)"] = item
            }
        }
        return found.values.map { item in
            var item = item
            item.isMarked = marked.contains(item.id)
            return item
        }
        .sorted { a, b in
            let x = ComicName.value(a.number), y = ComicName.value(b.number)
            if let x, let y, x != y { return x < y }
            if (x == nil) != (y == nil) { return x != nil }
            return a.number < b.number
        }
    }

    private static func with(_ entry: TrackedEntry, _ book: Book) -> TrackedEntry {
        var entry = entry
        if !entry.copies.contains(where: { $0.id == book.id }) { entry.copies.append(book) }
        entry.isOut = true      // you have it, so it's out
        return entry
    }

    /// Puts together the progress of every tracked series.
    static func progress(tracked: [ReleaseSeries], releases: [String: [Release]], local: [Book], notes: TrackedNotes,
                         today: Day = .today) -> [String: TrackedProgress] {
        let groups = Dictionary(grouping: local) { key($0.seriesTitle ?? $0.title) }
        var all: [String: TrackedProgress] = [:]
        for series in tracked {
            let links = notes.links[series.id]
            let own = links.map { $0.compactMap { $0.hasPrefix("local:") ? groups[String($0.dropFirst(6))] : nil }.flatMap { $0 } }
                ?? groups[key(series.name)] ?? []
            // A download is the same book as on Komga, which has the newer progress.
            let komga = notes.komga[series.id] ?? [], ids = Set(komga.map(\.id))
            let books = own.filter { !ids.contains($0.id) } + komga
            all[series.id] = TrackedProgress(series: series, entries: entries(
                for: series, releases: releases[series.id] ?? [], books: books, isLinked: links != nil,
                marked: notes.marked, today: today))
        }
        return all
    }
}
