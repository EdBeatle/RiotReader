import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum AniStatus: String, Codable, CaseIterable, Sendable {
    case planning = "PLANNING", current = "CURRENT", paused = "PAUSED", completed = "COMPLETED"
    case dropped = "DROPPED", repeating = "REPEATING"

    var label: String {
        switch self {
        case .planning: return "Plan to Read"
        case .current: return "Reading"
        case .paused: return "Paused"
        case .completed: return "Completed"
        case .dropped: return "Dropped"
        case .repeating: return "Rereading"
        }
    }
}

struct AniUser: Codable, Hashable, Sendable {
    let id: Int
    let name: String
}

/// Your own entry for a manga on AniList.
struct AniEntry: Codable, Hashable, Sendable {
    var id: Int
    var status: AniStatus?
    var progress: Int?
    var progressVolumes: Int?
    var updatedAt: Int?
}

/// A manga on AniList, named as in its API.
struct AniMedia: Codable, Hashable, Identifiable, Sendable {
    struct Title: Codable, Hashable, Sendable {
        var romaji: String?
        var english: String?
        var native: String?
        var userPreferred: String?
    }
    struct Cover: Codable, Hashable, Sendable { var large: String? }
    struct Link: Codable, Hashable, Sendable {
        var url: String?
        var site: String?
        var type: String?
        var language: String?
        var isDisabled: Bool?
    }
    struct Year: Codable, Hashable, Sendable { var year: Int? }

    let id: Int
    var title: Title
    var synonyms: [String]?
    var format: String?
    var status: String?
    var volumes: Int?
    var chapters: Int?
    var coverImage: Cover?
    var startDate: Year?
    var siteUrl: String?
    /// Optional, like the rest, so lists saved by version 1.8 still load.
    var externalLinks: [Link]?
    var mediaListEntry: AniEntry?

    var name: String { title.userPreferred ?? title.english ?? title.romaji ?? title.native ?? "Untitled" }
    /// What the English edition is called, for finding its releases.
    var englishName: String { title.english ?? name }
    var cover: URL? { coverImage?.large.flatMap(URL.init(string:)) }
    /// Official sites and apps that offer it, such as MANGA Plus.
    var readingLinks: [(title: String, url: URL)] {
        (externalLinks ?? []).compactMap { link in
            guard link.type == "STREAMING", link.isDisabled != true, let site = link.site,
                  let url = link.url.flatMap(URL.init(string:)), url.scheme == "https" || url.scheme == "http" else { return nil }
            return (link.language.map { "\(site) (\($0))" } ?? site, url)
        }
    }
    var isNovel: Bool { format == "NOVEL" }
    var isFinished: Bool { status == "FINISHED" }

    var keys: Set<String> {
        let names = [title.romaji, title.english, title.native, title.userPreferred].compactMap { $0 } + (synonyms ?? [])
        return Set(names.filter { !$0.isEmpty }.map(TrackedMatch.key))
    }
}

/// How far a comic file takes you.
struct AniReading: Codable, Hashable, Sendable {
    var volume: Int?
    var chapter: Int?

    var isEmpty: Bool { volume == nil && chapter == nil }

    func merged(_ other: AniReading) -> AniReading {
        AniReading(volume: [volume, other.volume].compactMap { $0 }.max(), chapter: [chapter, other.chapter].compactMap { $0 }.max())
    }

    func isFurther(than other: AniReading) -> Bool {
        let mine: Int = volume ?? 0, theirs: Int = other.volume ?? 0
        if mine != theirs { return mine > theirs }
        return (chapter ?? 0) > (other.chapter ?? 0)
    }

    /// - Parameter names: the file names of its pages, which in many manga
    ///   releases say the chapter: "Title v03 - c021 - p004".
    static func from(_ book: Book, names: [String] = []) -> AniReading {
        var reading = AniReading(chapter: lastChapter(in: names))
        guard let own = TrackedMatch.numbering(of: book), let value = Double(own.text) else { return reading }
        // Files often don't say what they number; volumes are much longer.
        let isVolume = own.isVolume || (!own.isIssue && book.media.pagesCount >= 90)
        if !isVolume {
            reading.chapter = max(reading.chapter ?? 0, Int(value))
        } else if !TrackedMatch.isEdition(book.name) && !TrackedMatch.isEdition(book.seriesTitle ?? "") {
            // The second deluxe edition isn't the second volume.
            reading.volume = Int(value)
        }
        return reading
    }

    static func lastChapter(in names: [String]) -> Int? {
        let mark = #/(?:^|[^a-zA-Z0-9])c(?:h(?:ap(?:ter)?)?)?[\s._\-]*(\d{1,4})(?=x\d|[^0-9a-zA-Z]|$)/#.ignoresCase()
        let found = names.compactMap { $0.matches(of: mark).last.flatMap { Int($0.1) } }
        // Most pages must say so, or it's something else that looks like it.
        guard !found.isEmpty, found.count * 2 >= names.count else { return nil }
        return found.max()
    }
}

/// An update to your AniList entry. Only what is set gets sent.
struct AniChange: Hashable, Sendable {
    var status: AniStatus?
    var volumes: Int?
    var chapters: Int?
    var started: Day?
    var completed: Day?
}

extension AniMedia {
    /// What reading this far changes on AniList, or nil for nothing. It only
    /// ever goes forward, so an older volume read again changes nothing.
    func change(for reading: AniReading, today: Day = .today) -> AniChange? {
        let entry = mediaListEntry
        if entry?.status == .completed { return nil }
        var change = AniChange()
        // A number beyond the last one means the file counts differently.
        if let volume = reading.volume, volume > entry?.progressVolumes ?? 0, volume <= volumes ?? .max { change.volumes = volume }
        if let chapter = reading.chapter, chapter > entry?.progress ?? 0, chapter <= chapters ?? .max { change.chapters = chapter }
        guard change != AniChange() else { return nil }

        if entry?.status == .repeating { return change }
        let hasLastVolume = volumes != nil && change.volumes == volumes
        let hasLastChapter = chapters != nil && change.chapters == chapters
        let isDone = isFinished && (hasLastVolume || hasLastChapter)
        if isDone {
            change.status = .completed
            change.volumes = volumes ?? change.volumes
            change.chapters = chapters ?? change.chapters
            change.completed = today
        } else if entry?.status != .current {
            change.status = .current
        }
        if entry == nil || entry?.status == .planning { change.started = today }
        return change
    }
}

enum AniListError: LocalizedError, Equatable {
    case signedOut, unreachable, busy, badData, server(String)

    var errorDescription: String? {
        switch self {
        case .signedOut: return "AniList didn't accept the token. Sign in again to get a new one; they last one year."
        case .unreachable: return "AniList can't be reached. Check your internet connection."
        case .busy: return "AniList is asking for a pause. Try again in a few minutes."
        case .badData: return "AniList sent something this app can't read."
        case .server(let message): return "AniList says: \(message)"
        }
    }
}

actor AniListClient {
    static let home = URL(string: "https://graphql.anilist.co")!

    private let token: String
    private let url: URL
    private let session: URLSession
    private var recent: [Date] = []

    init(token: String, url: URL = AniListClient.home) {
        self.token = token
        self.url = url
        let setup = URLSessionConfiguration.ephemeral
        setup.timeoutIntervalForRequest = 20
        session = URLSession(configuration: setup)
    }

    /// Finds the token in whatever was pasted: alone, quoted or in an address.
    static func token(in text: String) -> String {
        var text = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
        if let start = text.range(of: "access_token=") { text = String(text[start.upperBound...].prefix { $0 != "&" }) }
        return text.components(separatedBy: .whitespacesAndNewlines).joined()
    }

    /// Where AniList sends you after signing in. The sign-in window catches it.
    static let scheme = "riotreader"
    static let redirect = "riotreader://anilist"

    static func signInPage(clientID: String) -> URL? {
        guard !clientID.isEmpty, clientID.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return URL(string: "https://anilist.co/api/v2/oauth/authorize?client_id=\(clientID)&response_type=token")
    }

    private static let entryFields = "id status progress progressVolumes updatedAt"
    private static let mediaFields = """
        id title { romaji english native userPreferred } synonyms format status volumes chapters \
        coverImage { large } startDate { year } siteUrl externalLinks { url site type language isDisabled }
        """

    func viewer() async throws -> AniUser {
        struct Reply: Decodable { let Viewer: AniUser }
        let reply: Reply = try await send("query { Viewer { id name } }", [:])
        return reply.Viewer
    }

    /// Everything on your manga list.
    func list(user: Int) async throws -> [AniMedia] {
        struct Entry: Decodable {
            let id: Int
            let status: AniStatus?
            let progress: Int?
            let progressVolumes: Int?
            let updatedAt: Int?
            let media: AniMedia?
        }
        struct Group: Decodable { let entries: [Entry?]? }
        struct Collection: Decodable { let lists: [Group?]?; let hasNextChunk: Bool? }
        struct Reply: Decodable { let MediaListCollection: Collection }

        let query = """
            query ($user: Int, $chunk: Int) { MediaListCollection(userId: $user, type: MANGA, chunk: $chunk, perChunk: 500) {
            hasNextChunk lists { entries { \(Self.entryFields) media { \(Self.mediaFields) } } } } }
            """
        var found: [Int: AniMedia] = [:]
        for chunk in 1...20 {
            let reply: Reply = try await send(query, ["user": user, "chunk": chunk])
            // Custom lists repeat entries.
            for entry in (reply.MediaListCollection.lists ?? []).compactMap({ $0?.entries }).joined().compactMap({ $0 }) {
                guard var media = entry.media else { continue }
                media.mediaListEntry = AniEntry(id: entry.id, status: entry.status, progress: entry.progress,
                                                progressVolumes: entry.progressVolumes, updatedAt: entry.updatedAt)
                found[media.id] = media
            }
            if reply.MediaListCollection.hasNextChunk != true { break }
        }
        return found.values.sorted { $0.name.compare($1.name, options: [.numeric, .caseInsensitive]) == .orderedAscending }
    }

    func search(_ text: String) async throws -> [AniMedia] {
        try await page("search: $search, sort: SEARCH_MATCH, isAdult: false", declare: "$search: String", ["search": text])
    }

    func media(_ ids: [Int]) async throws -> [AniMedia] {
        var all: [AniMedia] = []
        for start in stride(from: 0, to: ids.count, by: 50) {
            all += try await page("id_in: $ids", declare: "$ids: [Int]", ["ids": Array(ids[start..<min(start + 50, ids.count)])])
        }
        return all
    }

    private func page(_ filter: String, declare: String, _ variables: [String: Any]) async throws -> [AniMedia] {
        struct Page: Decodable { let media: [AniMedia] }
        struct Reply: Decodable { let Page: Page }
        let reply: Reply = try await send("""
            query (\(declare)) { Page(perPage: 50) { media(type: MANGA, \(filter)) {
            \(Self.mediaFields) mediaListEntry { \(Self.entryFields) } } } }
            """, variables)
        return reply.Page.media
    }

    /// Changes your entry, or adds one.
    func save(_ change: AniChange, media: Int) async throws -> AniEntry {
        struct Reply: Decodable { let SaveMediaListEntry: AniEntry }
        func date(_ day: Day) -> [String: Int] { ["year": day.year, "month": day.month, "day": day.day] }
        // AniList leaves alone whatever isn't mentioned.
        var values: [(name: String, type: String, value: Any)] = [("mediaId", "Int", media)]
        if let status = change.status { values.append(("status", "MediaListStatus", status.rawValue)) }
        if let volumes = change.volumes { values.append(("progressVolumes", "Int", volumes)) }
        if let chapters = change.chapters { values.append(("progress", "Int", chapters)) }
        if let started = change.started { values.append(("startedAt", "FuzzyDateInput", date(started))) }
        if let completed = change.completed { values.append(("completedAt", "FuzzyDateInput", date(completed))) }
        let declared = values.map { "$\($0.name): \($0.type)" }.joined(separator: ", ")
        let passed = values.map { "\($0.name): $\($0.name)" }.joined(separator: ", ")
        let reply: Reply = try await send("mutation (\(declared)) { SaveMediaListEntry(\(passed)) { \(Self.entryFields) } }",
                                          Dictionary(uniqueKeysWithValues: values.map { ($0.name, $0.value) }))
        return reply.SaveMediaListEntry
    }

    // MARK: Requests

    private struct Answer<T: Decodable>: Decodable { let data: T? }
    private struct Failure: Decodable {
        struct Item: Decodable { let message: String }
        let errors: [Item]?
    }

    private func send<T: Decodable>(_ query: String, _ variables: [String: Any]) async throws -> T {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("RiotReader (personal use)", forHTTPHeaderField: "User-Agent")

        for attempt in 1...2 {
            try await waitForTurn()
            let data: Data, response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch {
                throw AniListError.unreachable
            }
            let http = response as? HTTPURLResponse
            let code = http?.statusCode ?? 0
            if code == 429 {
                let wait = http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 60
                guard attempt == 1, wait <= 65 else { throw AniListError.busy }
                try await Task.sleep(nanoseconds: UInt64((max(0, wait) + 1) * 1_000_000_000))
                continue
            }
            let message = (try? JSONDecoder().decode(Failure.self, from: data))?.errors?.first?.message
            if code == 401 || message?.localizedCaseInsensitiveContains("invalid token") == true { throw AniListError.signedOut }
            if let message { throw AniListError.server(message) }
            guard code == 200 else { throw AniListError.server("error \(code)") }
            guard let answer = try? JSONDecoder().decode(Answer<T>.self, from: data).data else { throw AniListError.badData }
            return answer
        }
        throw AniListError.busy
    }

    /// AniList currently allows 30 requests a minute; this stays below it.
    private func waitForTurn() async throws {
        while true {
            let now = Date()
            recent.removeAll { now.timeIntervalSince($0) > 60 }
            if recent.count < 25 {
                recent.append(now)
                return
            }
            try await Task.sleep(nanoseconds: UInt64(max(0.2, 60.5 - now.timeIntervalSince(recent[0])) * 1_000_000_000))
        }
    }
}

/// What the app keeps about AniList between launches.
struct AniListFile: Codable, Equatable, Sendable {
    var user: AniUser?
    /// Your list as last seen, to show it without a connection.
    var list: [AniMedia] = []
    /// Series linked by hand, by `TrackedMatch.key` of their name.
    var links: [String: Int] = [:]
    /// Series that must not be matched.
    var unlinked: Set<String> = []
    /// Linked manga that aren't on your list yet.
    var others: [Int: AniMedia] = [:]
    /// Progress that still has to reach AniList.
    var waiting: [Int: AniReading] = [:]
    var isAutomatic = true

    static func load(_ url: URL) -> AniListFile {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(AniListFile.self, from: $0) } ?? AniListFile()
    }

    func save(_ url: URL) { try? JSONEncoder().encode(self).write(to: url, options: .atomic) }

    func media(id: Int) -> AniMedia? { list.first { $0.id == id } ?? others[id] }

    /// The names of everything on the list. A name shared by two manga matches
    /// neither, since a wrong guess would change the wrong entry.
    func index() -> [String: Int] {
        var found: [String: Set<Int>] = [:]
        for media in list where !media.isNovel { for key in media.keys { found[key, default: []].insert(media.id) } }
        return found.compactMapValues { $0.count == 1 ? $0.first : nil }
    }

    /// Puts a changed manga where it belongs.
    mutating func update(_ media: AniMedia) {
        if let index = list.firstIndex(where: { $0.id == media.id }) {
            list[index] = media
        } else if media.mediaListEntry != nil {
            list.append(media)
            others[media.id] = nil
        } else {
            others[media.id] = media
        }
    }
}

enum AniListSync {
    /// Sends progress, starting from what AniList has right now, since another
    /// app may have changed it. Reports each one as it is dealt with.
    static func push(_ waiting: [Int: AniReading], using client: AniListClient, done: (Int, AniMedia?) async -> Void) async throws {
        guard !waiting.isEmpty else { return }
        let current = Dictionary(try await client.media(waiting.keys.sorted()).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for (id, reading) in waiting.sorted(by: { $0.key < $1.key }) {
            guard var media = current[id] else {
                await done(id, nil)         // no longer on AniList
                continue
            }
            if let change = media.change(for: reading) { media.mediaListEntry = try await client.save(change, media: id) }
            await done(id, media)
        }
    }
}
