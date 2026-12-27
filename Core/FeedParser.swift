import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

enum FeedError: LocalizedError, Equatable {
    case badAddress, notFeed, damaged, tooBig, unreachable, needsLogin, gone, alreadyAdded, noSubscriptions, offline
    /// Asked to come back later; the seconds, where the site says.
    case busy(Int?)
    case server(Int)

    var errorDescription: String? {
        switch self {
        case .badAddress: return "That isn't a web address."
        case .notFeed: return "There's no RSS or Atom feed at that address."
        case .damaged: return "This feed has errors, so it can't be read."
        case .tooBig: return "This feed is too big to load."
        case .unreachable: return "The site can't be reached right now."
        case .offline: return "This iPad is offline."
        case .needsLogin: return "This feed needs you to sign in, which isn't supported."
        case .gone: return "This feed doesn't exist anymore."
        case .alreadyAdded: return "You already follow this feed."
        case .noSubscriptions: return "There are no feeds in this file."
        case .busy: return "The site is asking for a pause. The app will try again later."
        case .server(let code): return "The site has a problem right now (error \(code))."
        }
    }
}

/// A feed as read from its document, whatever its format.
struct FeedDocument: Equatable, Sendable {
    struct Item: Equatable, Sendable {
        /// What makes it the same entry next time: its GUID or Atom ID, else
        /// its address.
        var key: String
        var title: String
        var link: String?
        var date: Date?
        var author: String?
        var summary: String
        /// A magnet, or the address of a torrent file.
        var torrent: String?
    }

    var title: String?
    var site: String?
    /// Minutes the feed asks to be left alone for.
    var pause: Int?
    var items: [Item]
}

/// Reads RSS 2.0 and Atom, and the older RSS 1.0. Does no networking.
final class FeedParser: NSObject, XMLParserDelegate {
    private struct Draft {
        var id: String?, link: String?, title = "", summary: String?, content: String?, author: String?
        var published: Date?, updated: Date?, torrent: String?
    }

    private static let atom = "http://www.w3.org/2005/Atom"
    private static let longest = 1000

    private let address: URL?
    private var path: [String] = []
    private var text = ""
    private var draft: Draft?
    /// How deep the current entry's own element is.
    private var depth = 0
    private var type = ""
    private var isFeed = false
    private var title: String?, site: String?, pause: Int?
    private var drafts: [Draft] = []

    private init(address: URL?) { self.address = address }

    /// - Parameter charset: from the reply's header, for documents that don't say.
    static func parse(_ data: Data, address: URL? = nil, charset: String? = nil) throws -> FeedDocument {
        // Entities of its own have no place in a feed, and can be used to
        // exhaust memory.
        if data.range(of: Data("<!ENTITY".utf8)) != nil { throw FeedError.damaged }
        if let result = read(data, address) { return result }
        // Many feeds have small mistakes, such as "&nbsp;" or a stray "&".
        if let repaired = repaired(data, charset: charset), let result = read(repaired, address) { return result }
        let start = String(decoding: data.prefix(4000), as: UTF8.self).lowercased()
        throw start.contains("<rss") || start.contains("<feed") || start.contains("<rdf:rdf") ? FeedError.damaged : FeedError.notFeed
    }

    private static func read(_ data: Data, _ address: URL?) -> FeedDocument? {
        let reader = FeedParser(address: address)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = reader
        guard parser.parse(), reader.isFeed else { return nil }
        return reader.document()
    }

    private static func repaired(_ data: Data, charset: String?) -> Data? {
        let start = String(decoding: data.prefix(200), as: UTF8.self)
        let declared = start.firstMatch(of: #/encoding=["']([\w\-]+)["']/#).map { String($0.1) } ?? charset
        let isLatin = declared.map { ["iso-8859-1", "windows-1252", "latin1"].contains($0.lowercased()) } ?? false
        let utf8 = isLatin ? nil : String(data: data, encoding: .utf8)
        guard var text = utf8 ?? String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1) else { return nil }
        // Whatever the declaration said, it is UTF-8 from here on.
        if let declaration = text.firstMatch(of: #/^\s*(?:\u{FEFF})?\s*<\?xml[^>]*\?>/#) { text.removeSubrange(declaration.range) }
        text = String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.value >= 32 || $0.value == 9 || $0.value == 10 || $0.value == 13 }))
        guard let first = text.firstIndex(of: "<") else { return nil }
        text.removeSubrange(..<first)
        var result = "", rest = text[...]
        result.reserveCapacity(text.count)
        while let mark = rest.firstIndex(where: { $0 == "&" || $0 == "<" }) {
            result += rest[..<mark]
            rest = rest[mark...]
            if rest.hasPrefix("<![CDATA["), let end = rest.range(of: "]]>") {
                result += rest[..<end.upperBound]
                rest = rest[end.upperBound...]
            } else if rest.first == "&", let name = rest.prefixMatch(of: #/&(#\d{1,7}|#[xX][0-9a-fA-F]{1,6}|\w{2,10});/#) {
                let word = String(name.1)
                if ["amp", "lt", "gt", "quot", "apos"].contains(word) || word.hasPrefix("#") { result += name.0 } else { result += PlainText.entities[word] ?? "&amp;\(word);" }
                rest = rest[name.range.upperBound...]
            } else {
                // A "<" that opens nothing is just a sign.
                let opens = rest.dropFirst().first.map { $0.isLetter || "/!?_".contains($0) } ?? false
                result += rest.first == "&" ? "&amp;" : opens ? "<" : "&lt;"
                rest = rest.dropFirst()
            }
        }
        return Data((result + rest).utf8)
    }

    // MARK: Building

    private func document() -> FeedDocument {
        // An ID that several entries share identifies none of them.
        var uses: [String: Set<String>] = [:]
        for draft in drafts { if let id = draft.id { uses[id, default: []].insert(draft.link ?? draft.title) } }
        var known: Set<String> = []
        let items: [FeedDocument.Item] = drafts.compactMap { draft in
            let body = PlainText.from(html: draft.content ?? draft.summary ?? "", limit: Self.longest)
            let date = draft.published ?? draft.updated
            let link = draft.link.flatMap(web)
            var title = PlainText.line(draft.title)
            if title.isEmpty { title = String(body.prefix { $0 != "\n" }.prefix(120)) }
            var key: String
            if let id = draft.id, uses[id]?.count == 1 {
                key = "id:" + id
            } else if let link = draft.link, !link.isEmpty {
                key = "url:" + link
            } else {
                guard !title.isEmpty else { return nil }
                key = "text:\(title)|\(date.map { Int($0.timeIntervalSince1970) } ?? 0)"
            }
            // Absurdly long IDs are only told apart by their start.
            key = String(key.prefix(1000))
            guard known.insert(key).inserted else { return nil }
            let author = String(PlainText.line(draft.author ?? "").prefix(100))
            title = title.isEmpty ? "Untitled" : String(title.prefix(300))
            return FeedDocument.Item(key: key, title: title, link: link, date: date, author: author.isEmpty ? nil : author,
                                     summary: body, torrent: draft.torrent)
        }
        return FeedDocument(title: title.map(PlainText.line), site: site.flatMap(web), pause: pause, items: items)
    }

    /// Only web addresses can be opened; relative ones are completed.
    private func web(_ link: String) -> String? {
        guard let url = URL(string: link, relativeTo: address)?.absoluteURL, let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url.absoluteString
    }

    /// Recognised by what it is, never by where it comes from.
    private func torrent(_ link: String, type: String = "") -> String? {
        if link.lowercased().hasPrefix("magnet:?") { return link }
        guard let web = web(link), type.lowercased().contains("bittorrent") || URL(string: web)?.pathExtension.lowercased() == "torrent" else { return nil }
        return web
    }

    // MARK: XMLParserDelegate

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        let isAtom = namespaceURI == Self.atom
        path.append(element)
        if path.count == 1 { isFeed = ["rss", "feed", "RDF"].contains(element) }

        if draft == nil {
            if (element == "item" && !isAtom) || (element == "entry" && isAtom) {
                draft = Draft()
                depth = path.count
            } else {
                if path.count <= 3 {
                    text = ""
                    type = attributes["type"] ?? (isAtom ? "text" : "")
                }
                // The feed's own page.
                if element == "link", isAtom, path.count == 2, site == nil, (attributes["rel"] ?? "alternate") == "alternate" { site = attributes["href"] }
            }
            return
        }
        guard path.count == depth + 1 else {
            // Inside a field: formatted text, or the name of an author.
            if element == "name", path[path.count - 2] == "author" { text = "" } else if PlainText.breaks.contains(element.lowercased()) { text += "<\(element)>" }
            return
        }
        text = ""
        type = attributes["type"] ?? (isAtom ? "text" : "")
        if element == "link", isAtom {
            let rel = attributes["rel"] ?? "alternate", href = attributes["href"] ?? ""
            if rel == "alternate", draft?.link == nil { draft?.link = href }
            if draft?.torrent == nil { draft?.torrent = torrent(href, type: type) }
        } else if element == "enclosure", let url = attributes["url"], draft?.torrent == nil {
            draft?.torrent = torrent(url.trimmingCharacters(in: .whitespacesAndNewlines), type: type)
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        // Here the tags were read already, so what looks like one is text.
        text += type == "xhtml" ? PlainText.escaped(string) : string
    }
    func parser(_ parser: XMLParser, foundCDATA block: Data) { text += String(decoding: block, as: UTF8.self) }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        defer { path.removeLast() }
        let isAtom = namespaceURI == Self.atom
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard draft != nil else {
            guard !value.isEmpty, path.count >= 2, ["channel", "feed"].contains(path[path.count - 2]) else { return }
            switch element {
            case "title" where title == nil: title = type == "text" ? PlainText.escaped(value) : value
            case "link" where !isAtom && site == nil: site = value
            case "ttl": pause = Int(value)
            default: break
            }
            return
        }
        if path.count == depth {
            if let draft { drafts.append(draft) }
            draft = nil
            return
        }
        if path.count > depth + 1 {
            if element == "name", path[path.count - 2] == "author" {
                fill(\.author, value)
            } else if PlainText.breaks.contains(element.lowercased()), element.lowercased() != "br" {
                text += "</\(element)>"
            }
            return
        }
        guard !value.isEmpty else { return }
        if value.count > 7, draft?.torrent == nil, value.prefix(8).lowercased() == "magnet:?" { draft?.torrent = value }
        switch element {
        case "title":
            // Some extensions have titles too; the entry's own comes from its format.
            if draft?.title.isEmpty == true { draft?.title = type == "text" ? PlainText.escaped(value) : value }
        case "link" where !isAtom:
            fill(\.link, value)
            if draft?.torrent == nil { draft?.torrent = torrent(value) }
        case "guid", "id": fill(\.id, value)
        case "description", "summary": fill(\.summary, value); findMagnet(value)
        case "encoded", "content": fill(\.content, value); findMagnet(value)
        case "author", "creator": fill(\.author, value)
        case "pubDate", "published", "issued", "date": fill(\.published, FeedDate.parse(value))
        case "updated", "modified": draft?.updated = FeedDate.parse(value)
        default: break
        }
    }

    /// The first value counts; extensions often repeat fields.
    private func fill<Value>(_ field: WritableKeyPath<Draft, Value?>, _ value: Value?) {
        if draft?[keyPath: field] == nil { draft?[keyPath: field] = value }
    }

    private func findMagnet(_ value: String) {
        guard draft?.torrent == nil, value.range(of: "magnet:?", options: .caseInsensitive) != nil,
              let input = try? TorrentInput.find(in: value), case .magnet(let magnet) = input else { return }
        draft?.torrent = magnet
    }
}

/// The many ways feeds write dates.
enum FeedDate {
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let zones = ["EST": -5, "EDT": -4, "CST": -6, "CDT": -5, "MST": -7, "MDT": -6, "PST": -8, "PDT": -7]

    static func parse(_ text: String) -> Date? {
        var words = text.split { $0.isWhitespace || $0 == "," }.map(String.init)
        guard let first = words.first else { return nil }
        // 2026-12-27T13:30:00.5-06:00, or just the day.
        let digits = Array(first.utf8.prefix(5))
        if digits.count == 5, digits[4] == 45, digits[..<4].allSatisfy({ (48...57).contains($0) }) {
            let parts = first.split(whereSeparator: { $0 == "T" || $0 == "t" }).map(String.init) + words.dropFirst()
            let day = parts[0].split(separator: "-").map { Int($0) }
            guard day.count == 3 else { return nil }
            var clock = parts.count > 1 ? parts[1] : "", zone = parts.count > 2 ? parts[2] : nil
            if let mark = clock.firstIndex(where: { "Zz+-".contains($0) }) {
                zone = String(clock[mark...])
                clock = String(clock[..<mark])
            }
            return date(day[0], day[1], day[2], clock, zone)
        }
        // Sun, 27 Dec 2026 13:30:00 -0600, or 27-Dec-26
        if first.first?.isLetter == true { words.removeFirst() }
        if let day = words.first, day.contains("-") { words.replaceSubrange(0..<1, with: day.split(separator: "-").map(String.init)) }
        guard words.count >= 3, let month = months.firstIndex(of: words[1].prefix(3).lowercased()), var year = Int(words[2]) else { return nil }
        if year < 100 { year += year < 70 ? 2000 : 1900 }
        return date(year, month + 1, Int(words[0]), words.count > 3 ? words[3] : "", words.count > 4 ? words[4] : nil)
    }

    private static func date(_ year: Int?, _ month: Int?, _ day: Int?, _ time: String, _ zone: String?) -> Date? {
        // Parts of a second don't matter here.
        let parts = time.split(separator: ":").map { Int($0.prefix { $0.isNumber }) }
        let hour = parts.first ?? 0, minute = parts.count > 1 ? parts[1] : 0, second = parts.count > 2 ? parts[2] : 0
        guard let year, let month, let day, let hour, let minute, let second, (1970...2200).contains(year), (1...12).contains(month), (1...31).contains(day),
              (0...24).contains(hour), (0...59).contains(minute), (0...60).contains(second) else { return nil }
        // Days since 1970, counting years from March so that leap days come last.
        let y = month <= 2 ? year - 1 : year
        let era = y / 400, ofEra = y - era * 400
        let ofYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let days = era * 146_097 + ofEra * 365 + ofEra / 4 - ofEra / 100 + ofYear - 719_468
        let clock = hour * 3600 + minute * 60 + second
        return Date(timeIntervalSince1970: Double(days * 86_400 + clock - offset(zone)))
    }

    private static func offset(_ zone: String?) -> Int {
        guard let zone else { return 0 }
        if let hours = zones[zone.uppercased()] { return hours * 3600 }
        let digits = zone.filter(\.isNumber)
        guard digits.count == 4, let value = Int(digits) else { return 0 }
        return (zone.hasPrefix("-") ? -1 : 1) * (value / 100 * 3600 + value % 100 * 60)
    }
}

/// Turns the HTML in feeds into text, so nothing in it can load or run.
enum PlainText {
    static let breaks: Set<String> = ["p", "br", "div", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "table", "blockquote", "section", "article"]
    static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—", "hellip": "…",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "laquo": "«", "raquo": "»", "bull": "•", "middot": "·", "copy": "©",
        "reg": "®", "trade": "™", "deg": "°", "euro": "€", "pound": "£", "yen": "¥", "cent": "¢", "times": "×", "iexcl": "¡", "iquest": "¿",
        "aacute": "á", "eacute": "é", "iacute": "í", "oacute": "ó", "uacute": "ú", "ntilde": "ñ", "uuml": "ü", "ouml": "ö", "auml": "ä",
        "Aacute": "Á", "Eacute": "É", "Iacute": "Í", "Oacute": "Ó", "Uacute": "Ú", "Ntilde": "Ñ", "Uuml": "Ü", "Ouml": "Ö", "Auml": "Ä",
        "agrave": "à", "egrave": "è", "ecirc": "ê", "ccedil": "ç", "szlig": "ß",
    ]

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
    }

    static func line(_ html: String) -> String {
        from(html: html, limit: 1000).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func from(html: String, limit: Int) -> String {
        let source = Array(html.unicodeScalars)
        var result = String.UnicodeScalarView(), i = 0, count = 0
        var isBlank = true, breaksOwed = 0
        // Without any tags, the line breaks are all there is.
        let isPlain = !html.contains("<")
        func isLetter(_ s: Unicode.Scalar) -> Bool { ("a"..."z").contains(s) || ("A"..."Z").contains(s) }

        func add(_ scalar: Unicode.Scalar) {
            // The quick check first; most text is plain letters.
            if scalar.value < 128 ? scalar.value == 32 || (9...13).contains(scalar.value) : scalar.properties.isWhitespace {
                isBlank = true
                return
            }
            if scalar.value < 32 || (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value) { return }
            if !result.isEmpty {
                if breaksOwed > 0 {
                    result.append(contentsOf: String(repeating: "\n", count: min(2, breaksOwed)).unicodeScalars)
                } else if isBlank {
                    result.append(" ")
                }
            }
            isBlank = false
            breaksOwed = 0
            result.append(scalar)
            count += 1
        }

        while i < source.count, count < limit {
            let scalar = source[i]
            if scalar == "<", i + 1 < source.count, isLetter(source[i + 1]) || source[i + 1] == "/" || source[i + 1] == "!" {
                var name = "", j = i + 1
                let closes = source[j] == "/"
                if closes { j += 1 }
                while j < source.count, isLetter(source[j]) || ("0"..."9").contains(source[j]) { name.unicodeScalars.append(source[j]); j += 1 }
                name = name.lowercased()
                while j < source.count, source[j] != ">" { j += 1 }
                i = j + 1
                if !closes, name == "script" || name == "style" {
                    // Skip to the closing tag, contents included.
                    while i < source.count, !(source[i] == "<" && i + 1 < source.count && source[i + 1] == "/") { i += 1 }
                } else if breaks.contains(name) {
                    breaksOwed += 1
                }
                continue
            }
            if scalar == "&", let end = source[i...].prefix(12).firstIndex(of: ";") {
                let word = String(String.UnicodeScalarView(source[(i + 1)..<end]))
                var found: String?
                if word.hasPrefix("#x") || word.hasPrefix("#X") {
                    found = UInt32(word.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map(String.init)
                } else if word.hasPrefix("#") {
                    found = UInt32(word.dropFirst()).flatMap(Unicode.Scalar.init).map(String.init)
                } else {
                    found = entities[word]
                }
                if let found {
                    found.unicodeScalars.forEach(add)
                    i = end + 1
                    continue
                }
            }
            if isPlain, scalar == "\n" { breaksOwed += 1 }
            add(scalar)
            i += 1
        }
        if i < source.count { result.append("…") }
        return String(result)
    }
}
