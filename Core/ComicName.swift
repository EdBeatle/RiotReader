import Foundation

/// What a comic's file name says about it.
/// "Avengers by Busiek & Perez Omnibus v02 (2024) (Digital) (Group)_optimized"
/// is number 2 of the series "Avengers by Busiek & Perez Omnibus".
struct ComicName: Equatable, Sendable {
    /// The name without release tags.
    var title: String
    var series: String
    /// Such as "v2" or "#13"; nil for a one-off.
    var number: String?

    init(title: String, series: String, number: String?) {
        self.title = title
        self.series = series
        self.number = number
    }

    /// - Parameter folder: names the series for files called just "001" or "Chapter 3".
    init(file: String, folder: String) {
        let clean = Self.withoutTags(file)
        guard let found = Self.findNumber(in: clean) else {
            self.init(title: clean, series: clean, number: nil)
            return
        }
        if found.series.isEmpty {
            self.init(title: "\(folder) \(found.number)", series: folder, number: found.number)
        } else {
            self.init(title: clean, series: found.series, number: found.number)
        }
    }

    /// Cuts everything from the first (tag) or [tag] on, which is where the
    /// year, source and release group start.
    private static func withoutTags(_ file: String) -> String {
        var text = file.replacingOccurrences(of: "_", with: " ")
        if !text.contains(" ") { text = text.replacingOccurrences(of: ".", with: " ") }
        // Tags in front: "[Group] Title".
        while let tag = text.prefixMatch(of: #/\s*[\[\(\{][^\]\)\}]*[\]\)\}]\s*/#), tag.range.upperBound < text.endIndex {
            text.removeSubrange(tag.range)
        }
        var title = text
        if let tag = text.firstMatch(of: #/\s*[\[\(\{]/#) {
            title = String(text[..<tag.range.lowerBound])
            // "X-Men (1991) 012 (1992)": the number comes after the year.
            if findNumber(in: title) == nil,
               let later = text[tag.range.lowerBound...].prefixMatch(of: #/\s*\(\d{4}(?:-\d{4})?\)\s*[-–]?\s*((?:#|v|vol\.?\s*)?\d+(?:\.\d+)?)\s*(?:[\(\[]|$)/#.ignoresCase()) {
                title += " " + later.1
            }
        }
        let tidy = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return tidy.isEmpty ? file : trimmed(tidy)
    }

    private static func findNumber(in text: String) -> (series: String, number: String)? {
        // From the most certain way of writing a number to the least.
        if let m = text.firstMatch(of: #/(?:^|[\s,\-–])(?:v|vol\.?|volume|tomo|book)\s*(\d+(?:\.\d+)?)(?![\d\w])/#.ignoresCase()) {
            return (trimmed(text[..<m.range.lowerBound]), "v" + plain(m.1))
        }
        if let m = text.firstMatch(of: #/(?:^|\s)#\s*(\d+(?:\.\d+)?)/#) {
            return (trimmed(text[..<m.range.lowerBound]), "#" + plain(m.1))
        }
        if let m = text.firstMatch(of: #/(?:^|[\s\-–])(?:c|ch\.?|chapter|issue|no\.?)\s*(\d+(?:\.\d+)?)(?![\d\w])/#.ignoresCase()) {
            return (trimmed(text[..<m.range.lowerBound]), "#" + plain(m.1))
        }
        if let m = text.firstMatch(of: #/(?:^|\s)(\d{1,3}(?:\.\d+)?)\s+of\s+\d+/#.ignoresCase()) {
            return (trimmed(text[..<m.range.lowerBound]), "#" + plain(m.1))
        }
        // "Batman 012 - The Joker": only with a leading zero, or three digits.
        if let m = text.firstMatch(of: #/\s(0\d+|\d{3})\s+[-–]\s/#) {
            return (trimmed(text[..<m.range.lowerBound]), "#" + plain(m.1))
        }
        // A number at the very end, unless it reads as a year.
        if let m = text.firstMatch(of: #/(?:^|\s)(\d{1,4}(?:\.\d+)?)$/#), !isYear(m.1) {
            return (trimmed(text[..<m.range.lowerBound]), "#" + plain(m.1))
        }
        return nil
    }

    private static func isYear(_ text: Substring) -> Bool { text.count == 4 && (text.hasPrefix("19") || text.hasPrefix("20")) }

    private static func trimmed<S: StringProtocol>(_ text: S) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: " -–—,:;.+"))
    }

    private static func plain(_ digits: Substring) -> String {
        let short = digits.drop { $0 == "0" }
        return short.isEmpty || short.hasPrefix(".") ? "0" + short : String(short)
    }

    /// The same for "Busiek & Perez" and "Busiek And Pérez".
    static func key(_ series: String) -> String {
        let folded = series.replacingOccurrences(of: "&", with: " and ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
        var words = folded.split { !$0.isLetter && !$0.isNumber }
        if words.count > 1, words.first == "the" { words.removeFirst() }
        return words.isEmpty ? series.lowercased() : words.joined(separator: " ")
    }

    static func value(_ number: String?) -> Double? {
        number.flatMap { Double($0.drop { !$0.isNumber }) }
    }
}

/// Comics shown together under one heading.
struct ComicGroup: Identifiable, Hashable, Sendable {
    let id: String
    var title: String
    var books: [Book]

    var finished: Int { books.filter { $0.readProgress?.completed == true }.count }
    var isStarted: Bool { books.contains { $0.readProgress != nil } }

    /// Groups by series, in alphabetical order, each one in number order.
    static func bySeries(_ books: [Book]) -> [ComicGroup] {
        let sets = Dictionary(grouping: books) { ComicName.key($0.seriesTitle ?? $0.title) }
        return sets.map { key, members in
            let sorted = members.sorted(by: inOrder)
            return ComicGroup(id: key, title: heading(for: sorted), books: sorted)
        }
        .sorted { $0.id.compare($1.id, options: .numeric) == .orderedAscending }
    }

    static func inOrder(_ a: Book, _ b: Book) -> Bool {
        let x = ComicName.value(a.metadata.number), y = ComicName.value(b.metadata.number)
        if let x, let y, x != y { return x < y }
        if (x == nil) != (y == nil) { return x != nil }
        return a.title.compare(b.title, options: [.numeric, .caseInsensitive]) == .orderedAscending
    }

    /// "Bleach 3-in-1 Edition v10–25"; a comic on its own keeps its full title.
    private static func heading(for books: [Book]) -> String {
        guard books.count > 1, let first = books.first else { return books.first?.title ?? "" }
        let series = first.seriesTitle ?? first.title
        let numbers = books.compactMap { ComicName.value($0.metadata.number) }
        guard !numbers.isEmpty else { return series }
        let mark = first.metadata.number.map { String($0.prefix { !$0.isNumber }) } ?? ""
        return "\(series) \(mark)\(ranges(numbers))"
    }

    static func ranges(_ numbers: [Double]) -> String {
        var runs: [(first: Double, last: Double)] = []
        for number in Set(numbers).sorted() {
            if let last = runs.last, number == last.last + 1 { runs[runs.count - 1].last = number } else { runs.append((number, number)) }
        }
        func text(_ n: Double) -> String { n == n.rounded() ? String(Int(n)) : String(n) }
        return runs.map { run in
            switch run.last - run.first {
            case 0: return text(run.first)
            case 1: return "\(text(run.first)), \(text(run.last))"
            default: return "\(text(run.first))–\(text(run.last))"
            }
        }
        .joined(separator: ", ")
    }
}
