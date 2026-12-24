import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum KomgaError: LocalizedError, Equatable {
    case unauthorized
    case notFound
    case fileMissing
    case notAnalysed
    case server(Int)
    case unreachable
    case notKomga

    var errorDescription: String? {
        switch self {
        case .unauthorized: return "Komga rejected the login. Check the API key, or the email and password."
        case .notFound: return "Komga could not find that item."
        case .fileMissing: return "Komga knows this comic but can't open its file. Check that the drive with your comics is connected to the server, then restart Komga."
        case .notAnalysed: return "Komga couldn't read this comic's file. It may be damaged or in a format Komga doesn't support."
        case .server(let code): return "Komga returned an error (\(code))."
        case .unreachable: return "Can't reach Komga. Check that the Pi is on, and that Tailscale is connected if you're away from home."
        case .notKomga: return "Something answered at that address, but it doesn't look like Komga."
        }
    }
}

enum ReadFilter: String, CaseIterable, Sendable {
    case all, unread, inProgress, read

    var komgaValue: String? {
        switch self {
        case .all: return nil
        case .unread: return "UNREAD"
        case .inProgress: return "IN_PROGRESS"
        case .read: return "READ"
        }
    }
}

actor KomgaClient {
    let config: ServerConfig
    private let session: URLSession
    private var current: URL?

    init(config: ServerConfig) {
        self.config = config
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 30
        settings.httpMaximumConnectionsPerHost = 6
        settings.urlCache = nil            // the app keeps its own page cache
        settings.requestCachePolicy = .reloadIgnoringLocalCacheData
        if case .apiKey = config.credentials {
            // Komga answers with an empty page when a request carries both an
            // API key and its session cookie, so never send the cookie back.
            settings.httpShouldSetCookies = false
            settings.httpCookieAcceptPolicy = .never
            settings.httpCookieStorage = nil
        }
        session = URLSession(configuration: settings)
    }

    var activeAddress: URL? { current }

    // MARK: Connection

    /// Finds the first address that answers and checks the login.
    @discardableResult
    func connect() async throws -> KomgaUser {
        var firstError: Error?
        for base in config.addresses {
            do {
                let data = try await fetch(makeRequest(base, "api/v2/users/me", timeout: 5))
                guard let user = try? JSONDecoder().decode(KomgaUser.self, from: data) else {
                    throw KomgaError.notKomga
                }
                current = base
                return user
            } catch {
                try Task.checkCancellation()
                // A login error says more than "unreachable" from the other address.
                if firstError == nil || (firstError as? KomgaError) == .unreachable { firstError = error }
            }
        }
        throw firstError ?? KomgaError.unreachable
    }

    // MARK: Browsing

    func libraries() async throws -> [Library] {
        try await get("api/v1/libraries")
    }

    func series(library: String? = nil, filter: ReadFilter = .all, search: String? = nil,
                sort: String = "metadata.titleSort,asc", page: Int = 0, size: Int = 60) async throws -> PageOf<Series> {
        var conditions: [[String: Any]] = [Self.isFalse("deleted")]
        if let library { conditions.append(Self.match("libraryId", library)) }
        if let status = filter.komgaValue { conditions.append(Self.match("readStatus", status)) }
        return try await runSearch("api/v1/series/list", conditions, search, sort, page, size)
    }

    /// Every series in a library, or in all of them.
    func allSeries(library: String? = nil) async throws -> [Series] {
        var all: [Series] = []
        var page = 0
        while true {
            let batch = try await series(library: library, page: page, size: 500)
            all += batch.content
            if batch.last ?? true || batch.content.isEmpty { return all }
            page += 1
        }
    }

    func seriesDetail(_ id: String) async throws -> Series { try await get("api/v1/series/\(id)") }

    func books(series: String? = nil, filter: ReadFilter = .all, search: String? = nil,
               sort: String = "metadata.numberSort,asc", page: Int = 0, size: Int = 60) async throws -> PageOf<Book> {
        var conditions: [[String: Any]] = [Self.isFalse("deleted")]
        if let series { conditions.append(Self.match("seriesId", series)) }
        if let status = filter.komgaValue { conditions.append(Self.match("readStatus", status)) }
        return try await runSearch("api/v1/books/list", conditions, search, sort, page, size)
    }

    /// Every book of a series, in order.
    func allBooks(series: String) async throws -> [Book] {
        var all: [Book] = []
        var number = 0
        while true {
            let page = try await books(series: series, page: number, size: 200)
            all += page.content
            if page.last ?? true || page.content.isEmpty { return all }
            number += 1
        }
    }

    func onDeck() async throws -> [Book] {
        let page: PageOf<Book> = try await get("api/v1/books/ondeck", ["page": "0", "size": "20"])
        return page.content
    }

    func collections(library: String) async throws -> [SeriesCollection] {
        let page: PageOf<SeriesCollection> = try await get("api/v1/collections", ["library_id": library, "unpaged": "true"])
        return page.content
    }

    func seriesInCollection(_ id: String) async throws -> [Series] {
        let page: PageOf<Series> = try await get("api/v1/collections/\(id)/series", ["unpaged": "true"])
        return page.content
    }

    // MARK: Books

    func book(_ id: String) async throws -> Book { try await get("api/v1/books/\(id)") }
    func pages(book id: String) async throws -> [BookPage] { try await get("api/v1/books/\(id)/pages") }

    /// The book after this one in its series, or nil at the end.
    func nextBook(after id: String) async throws -> Book? {
        do { return try await get("api/v1/books/\(id)/next") } catch KomgaError.notFound { return nil }
    }

    /// Asks for an image, or JSON so that errors arrive with a reason. Komga answers "*/*" with a raw PDF page for PDF books.
    func pageImage(book: String, page: Int) async throws -> Data {
        try await send("api/v1/books/\(book)/pages/\(page)", accept: "image/*, application/json;q=0.5")
    }

    func thumbnail(_ item: ThumbnailItem) async throws -> Data {
        try await send(item.path, accept: "image/*, application/json;q=0.5")
    }

    // MARK: Progress

    func setProgress(book: String, page: Int, completed: Bool) async throws {
        let body: [String: Any] = completed ? ["completed": true] : ["page": page, "completed": false]
        _ = try await send("api/v1/books/\(book)/read-progress", method: "PATCH", body: body)
    }

    func clearProgress(book: String) async throws {
        _ = try await send("api/v1/books/\(book)/read-progress", method: "DELETE")
    }

    func setSeriesRead(_ id: String, read: Bool) async throws {
        _ = try await send("api/v1/series/\(id)/read-progress", method: read ? "POST" : "DELETE")
    }

    // MARK: Plumbing

    private static func match(_ field: String, _ value: String) -> [String: Any] {
        [field: ["operator": "is", "value": value]]
    }

    private static func isFalse(_ field: String) -> [String: Any] {
        [field: ["operator": "isFalse"]]
    }

    private func runSearch<T: Decodable>(_ path: String, _ conditions: [[String: Any]], _ text: String?,
                                       _ sort: String, _ page: Int, _ size: Int) async throws -> PageOf<T> {
        var body: [String: Any] = ["condition": ["allOf": conditions]]
        var query = ["page": "\(page)", "size": "\(size)"]
        if let text, !text.isEmpty {
            body["fullTextSearch"] = text      // results come back by relevance
        } else {
            query["sort"] = sort
        }
        let data = try await send(path, method: "POST", query: query, body: body)
        return try JSONDecoder().decode(PageOf<T>.self, from: data)
    }

    private func get<T: Decodable>(_ path: String, _ query: [String: String] = [:]) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await send(path, query: query))
    }

    private func send(_ path: String, method: String = "GET", query: [String: String] = [:],
                      body: [String: Any]? = nil, accept: String = "application/json") async throws -> Data {
        if current == nil { try await connect() }
        guard let base = current else { throw KomgaError.unreachable }
        do {
            return try await fetch(makeRequest(base, path, method: method, query: query, body: body, accept: accept))
        } catch KomgaError.unreachable {
            // Moved between home Wi-Fi and Tailscale: look for a working address once.
            guard config.away != nil else { throw KomgaError.unreachable }
            if current == base { try await connect() }
            guard let other = current, other != base else { throw KomgaError.unreachable }
            return try await fetch(makeRequest(other, path, method: method, query: query, body: body, accept: accept))
        }
    }

    private func makeRequest(_ base: URL, _ path: String, method: String = "GET", query: [String: String] = [:],
                             body: [String: Any]? = nil, accept: String = "application/json",
                             timeout: TimeInterval = 30) throws -> URLRequest {
        var parts = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !query.isEmpty {
            parts?.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = parts?.url else { throw KomgaError.unreachable }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue(accept, forHTTPHeaderField: "Accept")
        let login = config.credentials.header
        request.setValue(login.value, forHTTPHeaderField: login.name)
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    /// Komga uses 404 for several problems and tells them apart in the message.
    private static func reason(forMissing data: Data) -> KomgaError {
        struct Body: Decodable { let message: String? }
        let message = (try? JSONDecoder().decode(Body.self, from: data))?.message ?? ""
        if message.contains("File not found") { return .fileMissing }
        if message.contains("analysis failed") { return .notAnalysed }
        return .notFound
    }

    private func fetch(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw KomgaError.unreachable
        }
        guard let http = response as? HTTPURLResponse else { throw KomgaError.notKomga }
        switch http.statusCode {
        case 200..<300: return data
        case 401, 403: throw KomgaError.unauthorized
        case 404: throw Self.reason(forMissing: data)
        default: throw KomgaError.server(http.statusCode)
        }
    }
}

enum ThumbnailItem: Hashable, Sendable {
    case series(id: String, version: String?)
    case book(id: String, version: String?)
    case page(book: String, number: Int)

    var path: String {
        switch self {
        case .series(let id, _): return "api/v1/series/\(id)/thumbnail"
        case .book(let id, _): return "api/v1/books/\(id)/thumbnail"
        case .page(let book, let number): return "api/v1/books/\(book)/pages/\(number)/thumbnail"
        }
    }

    /// The book and page to draw this from, for comics Komga doesn't have.
    var localPage: (book: String, page: Int)? {
        switch self {
        case .book(let id, _) where id.hasPrefix(LocalLibrary.localPrefix): return (id, 1)
        case .page(let id, let number) where id.hasPrefix(LocalLibrary.localPrefix): return (id, number)
        default: return nil
        }
    }

    /// Changes when Komga updates the item, so new covers replace old ones.
    var cacheKey: String {
        switch self {
        case .series(let id, let version): return "s-\(id)-\(version ?? "0")"
        case .book(let id, let version): return "b-\(id)-\(version ?? "0")"
        case .page(let book, let number): return "p-\(book)-\(number)"
        }
    }
}
