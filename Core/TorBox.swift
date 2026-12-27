import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum TorBoxError: LocalizedError, Equatable {
    case badKey, duplicate, notFound, unreachable, badData
    /// Too many requests; the seconds to wait, where TorBox says.
    case busy(Int?)
    /// A clear no, such as a plan limit, in words that can be shown.
    case refused(String)
    case server(Int)

    var errorDescription: String? {
        switch self {
        case .badKey: return "TorBox didn't accept the API key. Copy it again from Settings on torbox.app."
        case .duplicate: return "This torrent is already in your TorBox account."
        case .notFound: return "This torrent is no longer in your TorBox account."
        case .unreachable: return "TorBox can't be reached. Check your internet connection."
        case .badData: return "TorBox sent something this app can't read."
        case .busy(let seconds):
            guard let seconds else { return "TorBox has a limit on new torrents and requests. Wait a while and try again." }
            return seconds < 90 ? "TorBox is asking for a pause. Try again in \(max(1, seconds)) seconds."
                : "TorBox's hourly limit is reached. Try again in \((seconds + 59) / 60) minutes."
        case .refused(let reason): return reason
        case .server(let code): return "TorBox has a problem right now (error \(code)). Try again later."
        }
    }

    /// Whether the torrent may have been added all the same.
    var isUncertain: Bool {
        switch self {
        case .unreachable, .badData, .server: return true
        default: return false
        }
    }
}

/// A torrent in your TorBox account, named as in its API.
struct TorBoxTorrent: Decodable, Hashable, Identifiable, Sendable {
    struct File: Decodable, Hashable, Sendable {
        var name: String?
        var shortName: String?
        var size: Int64?
    }

    let id: Int
    var hash: String?
    var alternativeHashes: [String]?
    var name: String?
    var size: Int64?
    var progress: Double?
    var downloadSpeed: Double?
    var eta: Double?
    var seeds: Int?
    var peers: Int?
    var downloadState: String?
    var downloadFinished: Bool?
    var downloadPresent: Bool?
    var createdAt: String?
    var expiresAt: String?
    var files: [File]?

    var title: String { name.map(TorrentText.clean).flatMap { $0.isEmpty ? nil : $0 } ?? "Unnamed torrent" }
    /// TorBox says to go by these two, not by the state.
    var isReady: Bool { downloadFinished == true && downloadPresent == true }
    var fraction: Double { isReady ? 1 : min(1, max(0, progress ?? 0)) }
    var isStopped: Bool {
        let state = downloadState?.lowercased() ?? ""
        return state.contains("paused") || state.contains("stopped") || state.contains("failed") || state.contains("error") || state.contains("missing")
    }
    /// Still changing, so worth asking about again.
    var isActive: Bool { !isReady && !isStopped }

    var status: String {
        if isReady { return "Ready" }
        let state = downloadState ?? ""
        let lower = state.lowercased()
        if downloadFinished == true { return "Saving to TorBox" }
        if lower.contains("failed") || lower.contains("error") || lower.contains("missing") { return "Failed" }
        if lower.contains("stalled") { return "Stalled, no seeds" }
        if lower.contains("meta") { return "Getting details" }
        if lower.contains("checking") { return "Checking" }
        if lower.contains("queued") { return "Queued" }
        if lower.contains("paused") || lower.contains("stopped") { return "Paused" }
        if lower.contains("upload") || lower.contains("cached") || lower.contains("completed") { return "Finishing" }
        if lower.contains("download") || lower.hasSuffix("dl") { return "Downloading" }
        return state.isEmpty ? "Waiting" : state
    }

    func has(hash wanted: String?) -> Bool {
        guard let wanted else { return false }
        return hash?.lowercased() == wanted || (alternativeHashes ?? []).contains { $0.lowercased() == wanted }
    }
}

/// What TorBox answers when a torrent is added.
struct TorBoxAdded: Decodable, Hashable, Sendable {
    var torrentId: Int?
    /// Set instead when it has to wait for a free slot.
    var queuedId: Int?
    var hash: String?
    var name: String?
}

/// The official API at api.torbox.app. Separate from the WebDAV side, which
/// only reads files.
actor TorBoxClient {
    static let home = URL(string: "https://api.torbox.app/")!

    private let key: String
    private let base: URL
    private let session: URLSession

    init(key: String, base: URL = TorBoxClient.home) {
        self.key = key
        self.base = base
        let setup = URLSessionConfiguration.ephemeral
        setup.timeoutIntervalForRequest = 30
        session = URLSession(configuration: setup)
    }

    /// Throws unless the key works.
    func test() async throws {
        struct User: Decodable { let id: Int? }
        let _: User = try await get("user/me")
    }

    /// Everything in the account, straight from the source instead of TorBox's
    /// cache.
    func torrents() async throws -> [TorBoxTorrent] {
        /// Leaves out an entry it can't read instead of failing altogether.
        struct Lenient: Decodable {
            let torrent: TorBoxTorrent?
            init(from decoder: Decoder) throws { torrent = try? TorBoxTorrent(from: decoder) }
        }
        var all: [TorBoxTorrent] = []
        for page in 0..<20 {
            let part: [Lenient]
            do {
                part = try await get("torrents/mylist", ["bypass_cache": "true", "files": "false", "limit": "1000", "offset": "\(page * 1000)"])
            } catch TorBoxError.notFound {
                break       // how an empty list is answered
            }
            all += part.compactMap(\.torrent)
            if part.count < 1000 { break }
        }
        return all
    }

    func torrent(_ id: Int) async throws -> TorBoxTorrent {
        try await get("torrents/myitem", ["id": "\(id)", "bypass_cache": "true"])
    }

    /// Looks up the name, size and files of a magnet, which only has a hash.
    func details(hash: String) async throws -> (name: String?, size: Int64?, files: [TorrentFile.Entry]) {
        struct Info: Decodable {
            struct File: Decodable { let name: String?; let size: Int64? }
            let name: String?
            let size: Int64?
            let files: [File]?
        }
        let info: Info = try await get("torrents/torrentinfo", ["hash": hash, "timeout": "10", "use_cache_lookup": "true"])
        return (info.name.map(TorrentText.clean), info.size,
                (info.files ?? []).map { .init(path: TorrentText.clean($0.name ?? "File"), size: $0.size ?? 0) })
    }

    /// Adds a torrent. Never repeated by itself: a second try could add it twice
    /// or use up the hourly limit.
    func add(_ torrent: TorrentImport) async throws -> TorBoxAdded {
        let edge = "riot-\(UUID().uuidString)"
        var body = Data()
        switch torrent.payload {
        case .magnet(let magnet):
            body.append(Data("--\(edge)\r\nContent-Disposition: form-data; name=\"magnet\"\r\n\r\n\(magnet)\r\n".utf8))
        case .file(let data):
            body.append(Data("--\(edge)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"import.torrent\"\r\nContent-Type: application/x-bittorrent\r\n\r\n".utf8))
            body.append(data)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(edge)--\r\n".utf8))
        var request = request("torrents/createtorrent")
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("multipart/form-data; boundary=\(edge)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return try await send(request)
    }

    // MARK: Requests

    private func request(_ path: String, _ query: [String: String] = [:]) -> URLRequest {
        var parts = URLComponents(url: base.appendingPathComponent("v1/api/" + path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { parts?.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var request = URLRequest(url: parts?.url ?? base)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("RiotReader", forHTTPHeaderField: "User-Agent")
        return request
    }

    private func get<T: Decodable>(_ path: String, _ query: [String: String] = [:]) async throws -> T {
        try await send(request(path, query))
    }

    private struct Head: Decodable {
        var success: Bool?
        var error: String?
        var detail: String?
    }
    private struct Body<T: Decodable>: Decodable { let data: T? }

    private func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw TorBoxError.unreachable
        }
        let http = response as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let head = try? decoder.decode(Head.self, from: data)
        if let problem = Self.problem(code, head, wait: http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)) { throw problem }
        guard head?.success == true, let body = try? decoder.decode(Body<T>.self, from: data).data else { throw TorBoxError.badData }
        return body
    }

    private static func problem(_ code: Int, _ head: Head?, wait: Double?) -> TorBoxError? {
        let name = head?.error ?? ""
        if code == 429 { return .busy(wait.map { Int(min(86_400, max(0, $0)).rounded(.up)) }) }
        switch name {
        case "BAD_TOKEN", "NO_AUTH": return .badKey
        case "DUPLICATE_ITEM": return .duplicate
        case "ITEM_NOT_FOUND": return .notFound
        case "ACTIVE_LIMIT": return .refused("All the download slots of your TorBox plan are in use. Wait for one to finish and try again.")
        case "MONTHLY_LIMIT": return .refused("You've reached the monthly limit of your TorBox plan.")
        case "COOLDOWN_LIMIT": return .refused("Your TorBox account is in a cooldown period. Try again later.")
        case "DOWNLOAD_TOO_LARGE": return .refused("This torrent is larger than your TorBox plan allows.")
        case "PLAN_RESTRICTED_FEATURE": return .refused("Your TorBox plan doesn't include this.")
        case "BOZO_TORRENT": return .refused("TorBox couldn't read this torrent.")
        default: break
        }
        if code >= 500 || (name.hasSuffix("_ERROR") && name != "VALIDATION_ERROR") { return .server(max(code, 500)) }
        if code == 401 { return .badKey }
        if (200..<300).contains(code), head?.success != false { return nil }
        // TorBox's own explanation is better than a number.
        if let detail = head?.detail, !detail.isEmpty { return .refused("TorBox says: \(TorrentText.clean(detail))") }
        return code == 403 ? .badKey : .server(code)
    }
}

/// Torrents added from this app, to follow them later.
struct TorBoxRecord: Codable, Hashable, Identifiable, Sendable {
    var hash: String?
    var torrentID: Int?
    var queuedID: Int?
    var name: String
    var date: Date
    var id: String { "\(hash ?? "")-\(torrentID ?? 0)-\(queuedID ?? 0)" }

    func matches(_ torrent: TorBoxTorrent) -> Bool { torrentID == torrent.id || torrent.has(hash: hash) }
}

/// Adds a torrent without ever adding it twice.
enum TorBoxSubmit {
    enum Outcome: Equatable, Sendable {
        case added(TorBoxRecord)
        /// It was there already.
        case exists(TorBoxTorrent)
        /// The connection broke, and so did the check afterwards.
        case unknown
    }

    /// What the account already has, if it's the same torrent.
    static func existing(_ torrent: TorrentImport, using client: TorBoxClient) async throws -> TorBoxTorrent? {
        guard let hash = torrent.hash else { return nil }
        return try await client.torrents().first { $0.has(hash: hash) }
    }

    static func run(_ torrent: TorrentImport, using client: TorBoxClient) async throws -> Outcome {
        if let found = try await existing(torrent, using: client) { return .exists(found) }
        do {
            let answer = try await client.add(torrent)
            guard answer.torrentId != nil || answer.queuedId != nil else {
                if case .found(let record) = await look(for: torrent, using: client) { return .added(record) }
                return .unknown
            }
            return .added(TorBoxRecord(hash: torrent.hash ?? answer.hash?.lowercased(), torrentID: answer.torrentId, queuedID: answer.queuedId,
                                       name: torrent.name ?? answer.name.map(TorrentText.clean) ?? torrent.title, date: Date()))
        } catch TorBoxError.duplicate {
            // Added elsewhere a moment ago, or listed under another hash.
            if let found = try? await existing(torrent, using: client) { return .exists(found) }
            throw TorBoxError.duplicate
        } catch let error as TorBoxError where error.isUncertain {
            // It may have arrived before the connection broke.
            switch await look(for: torrent, using: client) {
            case .found(let record): return .added(record)
            case .absent: throw error
            case .unclear: return .unknown
            }
        }
    }

    private enum Look { case found(TorBoxRecord), absent, unclear }

    /// Looks in the account after an unclear answer.
    private static func look(for torrent: TorrentImport, using client: TorBoxClient) async -> Look {
        guard torrent.hash != nil, let list = try? await client.torrents() else { return .unclear }
        guard let found = list.first(where: { $0.has(hash: torrent.hash) }) else { return .absent }
        return .found(TorBoxRecord(hash: torrent.hash, torrentID: found.id, queuedID: nil, name: torrent.name ?? found.title, date: Date()))
    }
}
