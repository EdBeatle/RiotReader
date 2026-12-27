import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Downloads feeds. Knows nothing about what is done with them.
enum FeedFetcher {
    static let limit = 10_000_000

    struct Reply: Sendable {
        /// Nil when the feed hasn't changed since last time.
        var data: Data?
        var address: URL
        /// The address moved for good, so the new one should be used.
        var isMoved = false
        var tag: String?
        var modified: String?
        var charset: String?
    }

    /// Accepts what people type or copy: "example.com/feed", "feed://…".
    static func address(_ text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["feed://", "feed:"] where text.lowercased().hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)) }
        if !text.contains("://") { text = "https://" + text }
        guard !text.contains(where: \.isWhitespace), let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = url.host, host.contains(".") || host.lowercased() == "localhost" else { return nil }
        return url
    }

    static func load(_ address: URL, tag: String? = nil, modified: String? = nil) async throws -> Reply {
        var request = URLRequest(url: address)
        request.setValue("RiotReader (feed reader)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/rss+xml, application/atom+xml, application/xml;q=0.9, text/xml;q=0.8, */*;q=0.5", forHTTPHeaderField: "Accept")
        // So an unchanged feed costs next to nothing.
        if let tag { request.setValue(tag, forHTTPHeaderField: "If-None-Match") }
        if let modified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
        return try await FeedDownload().run(request)
    }

    /// The feed a web page points to, as browsers used to find it.
    static func link(inPage data: Data, at address: URL) -> URL? {
        let page = String(decoding: data.prefix(300_000), as: UTF8.self)
        for tag in page.matches(of: #/<link\b[^>]*>/#.ignoresCase()) {
            let text = String(tag.0)
            func value(_ name: String) -> String? {
                guard let found = text.range(of: "\\b\(name)\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)", options: [.regularExpression, .caseInsensitive]) else { return nil }
                return text[found].split(separator: "=", maxSplits: 1).last.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) }
            }
            guard value("rel")?.lowercased().contains("alternate") == true, let type = value("type")?.lowercased(),
                  type.contains("rss+xml") || type.contains("atom+xml"), let href = value("href") else { continue }
            if let url = URL(string: href.replacingOccurrences(of: "&amp;", with: "&"), relativeTo: address)?.absoluteURL,
               ["http", "https"].contains(url.scheme?.lowercased() ?? "") { return url }
        }
        return nil
    }
}

/// One download, stopped as soon as it gets too big.
private final class FeedDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<FeedFetcher.Reply, Error>?
    private var task: URLSessionDataTask?
    private var data = Data()
    private var isMoved = true
    private var hops = 0

    func run(_ request: URLRequest) async throws -> FeedFetcher.Reply {
        let setup = URLSessionConfiguration.ephemeral
        setup.timeoutIntervalForRequest = 20
        setup.timeoutIntervalForResource = 60
        // The app compares versions itself; a second cache would only confuse it.
        setup.urlCache = nil
        let session = URLSession(configuration: setup, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    waiting = continuation
                    self.task = task
                }
                task.resume()
                if Task.isCancelled { finish(.failure(CancellationError())) }
            }
        } onCancel: {
            finish(.failure(CancellationError()))
        }
    }

    private func finish(_ result: Result<FeedFetcher.Reply, Error>) {
        let (continuation, task) = lock.withLock {
            defer { waiting = nil }
            return (waiting, self.task)
        }
        guard let continuation else { return }
        continuation.resume(with: result)
        task?.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        lock.withLock {
            hops += 1
            // Only follow for good if every step on the way is meant for good.
            if response.statusCode != 301 && response.statusCode != 308 { isMoved = false }
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        let problem: FeedError?
        switch http?.statusCode ?? 0 {
        case 200..<300, 304: problem = response.expectedContentLength > Int64(FeedFetcher.limit) ? .tooBig : nil
        case 401, 403: problem = .needsLogin
        case 404, 410: problem = .gone
        case 429, 503: problem = .busy(http?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init).map { Int(min(86_400, max(0, $0))) })
        case let code: problem = .server(code)
        }
        completionHandler(problem == nil ? .allow : .cancel)
        if let problem { finish(.failure(problem)) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive part: Data) {
        let count = lock.withLock {
            data.append(part)
            return data.count
        }
        if count > FeedFetcher.limit { finish(.failure(FeedError.tooBig)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard error == nil, let http = task.response as? HTTPURLResponse, let address = http.url else {
            let codes: [URLError.Code] = [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff]
            let isOffline = (error as? URLError).map { codes.contains($0.code) } ?? false
            finish(.failure(isOffline ? FeedError.offline : .unreachable))
            return
        }
        finish(.success(lock.withLock {
            FeedFetcher.Reply(data: http.statusCode == 304 ? nil : data, address: address, isMoved: hops > 0 && isMoved,
                              tag: http.value(forHTTPHeaderField: "ETag"), modified: http.value(forHTTPHeaderField: "Last-Modified"),
                              charset: http.textEncodingName)
        }))
    }
}
