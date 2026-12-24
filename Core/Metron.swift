import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Comic issues from metron.cloud, a community database with an open API.
actor MetronClient {
    private let base: URL
    private let token: String
    private let session: URLSession
    private var recent: [Date] = []

    init(token: String, base: URL = URL(string: "https://metron.cloud/api/")!) {
        self.token = token
        self.base = base
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 30
        settings.urlCache = nil
        settings.httpShouldSetCookies = false
        session = URLSession(configuration: settings)
    }

    private struct Page<T: Decodable>: Decodable {
        let next: String?
        let results: [T]
    }

    private struct Issue: Decodable {
        struct Series: Decodable { let id: Int, name: String, yearBegan: Int? }
        let id: Int
        let series: Series
        let number: String?
        let storeDate: String?
        let coverDate: String?
        let image: String?

        var release: Release? {
            let known = storeDate.flatMap(Day.init(iso:))
            guard let day = known ?? coverDate.flatMap(Day.init(iso:)) else { return nil }
            let name = series.yearBegan.map { "\(series.name) (\($0))" } ?? series.name
            return Release(id: "comic|\(id)", kind: .comic, seriesID: "comic:\(series.id)", series: name,
                           number: number.map { $0.isEmpty ? "" : "#\($0)" } ?? "", day: day,
                           covers: image.flatMap { URL(string: $0) }.map { [$0] } ?? [],
                           link: URL(string: "https://metron.cloud/issue/\(id)/"),
                           isUndated: known == nil ? true : nil)
        }
    }

    private struct Series: Decodable {
        struct Named: Decodable { let name: String }
        let id: Int
        let series: String
        let yearBegan: Int?
        let yearEnd: Int?
        let issueCount: Int?
        let publisher: Named?
        let seriesType: Named?
    }

    /// Everything on sale between two days.
    func issues(from start: Day, to end: Day) async throws -> [Release] {
        try await issues(["store_date_range_after": start.iso, "store_date_range_before": end.iso])
    }

    /// Every issue of a series. Older ones often have only a cover date.
    func issues(series: Int) async throws -> [Release] {
        try await issues(["series_id": "\(series)"])
    }

    private func issues(_ query: [String: String]) async throws -> [Release] {
        var all: [Release] = []
        var number = 1
        while number <= 10 {
            let page: Page<Issue> = try await get("issue/", query.merging(["page": "\(number)"]) { _, new in new })
            all += page.results.compactMap(\.release)
            if page.next == nil { break }
            number += 1
        }
        return all.sorted { ($0.day, $0.title) < ($1.day, $1.title) }
    }

    func search(_ text: String) async throws -> [ReleaseSeries] {
        let page: Page<Series> = try await get("series/", ["q": text])
        let query = ComicName.key(text)
        func rank(_ series: Series) -> Int {
            let name = ComicName.key(series.series.replacingOccurrences(of: #"\s*\(\d{4}\)$"#, with: "", options: .regularExpression))
            return name == query ? 0 : name.hasPrefix(query) ? 1 : 2
        }
        // Closest name first; then series still running, newest first.
        return page.results.sorted { a, b in
            if rank(a) != rank(b) { return rank(a) < rank(b) }
            if (a.yearEnd == nil) != (b.yearEnd == nil) { return a.yearEnd == nil }
            return (a.yearBegan ?? 0) > (b.yearBegan ?? 0)
        }
        .map { item in
            let count = item.issueCount.map { $0 == 1 ? "1 issue" : "\($0) issues" }
            let ended = item.yearEnd.map { "ended \($0)" }
            return ReleaseSeries(id: "comic:\(item.id)", kind: .comic, name: item.series,
                                 detail: [item.publisher?.name, item.seriesType?.name, count, ended].compactMap { $0 }.joined(separator: " · "))
        }
    }

    private func get<T: Decodable>(_ path: String, _ query: [String: String]) async throws -> T {
        var parts = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        parts?.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = parts?.url else { throw ReleaseError.unreachable }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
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
                throw ReleaseError.unreachable
            }
            let http = response as? HTTPURLResponse
            switch http?.statusCode ?? 0 {
            case 200:
                let decoder = JSONDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                do { return try decoder.decode(T.self, from: data) } catch { throw ReleaseError.badData }
            case 401, 403: throw ReleaseError.badToken
            case 429:
                let wait = http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 60
                // A minute's limit is worth waiting for; the daily one is not.
                guard attempt == 1, wait <= 65 else { throw ReleaseError.busy }
                try await Task.sleep(nanoseconds: UInt64((wait + 1) * 1_000_000_000))
            case let code: throw ReleaseError.server(code)
            }
        }
        throw ReleaseError.busy
    }

    /// Metron allows 20 requests a minute. Staying at 18 leaves room for error.
    private func waitForTurn() async throws {
        while true {
            let now = Date()
            recent.removeAll { now.timeIntervalSince($0) > 60 }
            if recent.count < 18 {
                recent.append(now)
                return
            }
            try await Task.sleep(nanoseconds: UInt64(max(0.1, 60.5 - now.timeIntervalSince(recent[0])) * 1_000_000_000))
        }
    }
}
