import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(FoundationXML)
import FoundationXML
#endif

struct CloudConfig: Codable, Equatable, Sendable {
    var name: String
    var address: URL
    var user: String
    var password: String

    static let torBox = URL(string: "https://webdav.torbox.app/")!

    /// https unless the address says otherwise.
    static func parse(_ text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard var parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = parts.host, !host.isEmpty else { return nil }
        parts.user = nil
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        if !parts.path.hasSuffix("/") { parts.path += "/" }
        return parts.url
    }
}

enum CloudError: LocalizedError, Equatable {
    case unauthorized, notFound, unreachable, notWebDAV, noPartialReads, busy
    case server(Int)

    var errorDescription: String? {
        switch self {
        case .unauthorized: return "The login was rejected. Check the API key, or the user name and password."
        case .notFound: return "That file or folder is no longer there."
        case .unreachable: return "Can't reach the server. Check your internet connection."
        case .notWebDAV: return "Something answered at that address, but it isn't a WebDAV server."
        case .noPartialReads: return "This server only sends whole files, so the comic has to be downloaded first."
        case .busy: return "The server says there have been too many requests. Wait a minute and try again."
        case .server(let code): return "The server returned an error (\(code))."
        }
    }

    static func check(_ status: Int) -> CloudError? {
        switch status {
        case 200..<300: return nil
        case 401, 403: return .unauthorized
        case 404, 410: return .notFound
        case 429: return .busy
        default: return .server(status)
        }
    }
}

struct CloudItem: Codable, Hashable, Identifiable, Sendable {
    let url: URL
    let name: String
    let isFolder: Bool
    var size: Int64 = 0
    var modified: String?
    var id: URL { url }

    var type: String { (name as NSString).pathExtension.lowercased() }
    var isComic: Bool { !isFolder && ComicFile.extensions.contains(type) && !name.hasPrefix(".") }
    /// ZIP files can be read a page at a time; the others have to be downloaded.
    var isStreamable: Bool { type == "cbz" || type == "zip" }
    /// The same ID the file has once downloaded, so progress carries over.
    var comicID: String { LocalLibrary.identifier(name: name, size: size) }
}

/// A read-only WebDAV client. It lists, reads and downloads, and has no way to
/// change or delete anything on the server.
final class WebDAVClient: Sendable {
    let config: CloudConfig
    private let transfers: Transfers

    init(config: CloudConfig) {
        self.config = config
        transfers = Transfers(host: config.address.host)
    }

    private func request(_ url: URL, _ method: String = "GET") -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = method
        let login = Data("\(config.user):\(config.password)".utf8).base64EncodedString()
        request.setValue("Basic " + login, forHTTPHeaderField: "Authorization")
        request.setValue("RiotReader", forHTTPHeaderField: "User-Agent")
        return request
    }

    func list(_ folder: URL) async throws -> [CloudItem] {
        var request = request(folder, "PROPFIND")
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/><d:getlastmodified/></d:prop></d:propfind>
        """.utf8)
        let (data, response) = try await transfers.data(for: request)
        if let error = CloudError.check(response.statusCode) { throw error }
        guard response.statusCode == 207 else { throw CloudError.notWebDAV }
        return try WebDAVListing.parse(data, folder: folder)
    }

    /// Part of a file. Fails at once, without downloading the rest, if the
    /// server ignores the range.
    func read(_ url: URL, _ range: Range<Int64>) async throws -> Data {
        var request = request(url)
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        // Otherwise a proxy may compress the reply, and the range would be of that.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (data, response) = try await transfers.data(for: request, onlyStatus: 206)
        if let error = CloudError.check(response.statusCode) { throw error }
        guard response.statusCode == 206 else { throw CloudError.noPartialReads }
        return data
    }

    /// Downloads to a temporary file. A download that breaks off throws
    /// `Interrupted`, whose data continues it later.
    func download(_ url: URL, resuming: Data? = nil, progress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        let (file, response) = try await transfers.download(request(url), resuming: resuming, progress: progress)
        if let error = CloudError.check(response.statusCode) {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        return file
    }

    struct Interrupted: Error { let resume: Data? }
}

/// Reads the server's XML answer to a folder listing.
final class WebDAVListing: NSObject, XMLParserDelegate {
    private struct Entry { var href = "", isFolder = false, size: Int64 = 0, modified: String? }

    private var entries: [Entry] = []
    private var current: Entry?
    private var text = ""
    private var sawListing = false

    static func parse(_ data: Data, folder: URL) throws -> [CloudItem] {
        let reader = WebDAVListing()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = reader
        guard parser.parse(), reader.sawListing else { throw CloudError.notWebDAV }
        let own = path(folder)
        return reader.entries.compactMap { entry in
            guard let url = resolve(entry.href, folder: folder) else { return nil }
            let itemPath = path(url)
            // The folder lists itself; anything outside it is not ours to show.
            guard itemPath != own, itemPath.hasPrefix(own == "/" ? "/" : own + "/") else { return nil }
            let name = itemPath.split(separator: "/").last.map(String.init) ?? ""
            guard !name.isEmpty else { return nil }
            return CloudItem(url: url, name: name, isFolder: entry.isFolder, size: entry.size, modified: entry.modified)
        }
        .sorted {
            if $0.isFolder != $1.isFolder { return $0.isFolder }
            return $0.name.compare($1.name, options: [.numeric, .caseInsensitive]) == .orderedAscending
        }
    }

    private static func path(_ url: URL) -> String {
        let path = url.path                                 // already percent-decoded
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path.isEmpty ? "/" : path
    }

    /// Always stays on the server that was signed in to, whatever the listing says.
    private static func resolve(_ href: String, folder: URL) -> URL? {
        guard let parsed = URLComponents(string: encoded(href.trimmingCharacters(in: .whitespacesAndNewlines))),
              var parts = URLComponents(url: folder, resolvingAgainstBaseURL: true) else { return nil }
        let path = parsed.percentEncodedPath
        parts.percentEncodedPath = path.hasPrefix("/") ? path
            : (parts.percentEncodedPath.hasSuffix("/") ? parts.percentEncodedPath : parts.percentEncodedPath + "/") + path
        parts.percentEncodedQuery = nil
        return parts.url
    }

    /// Encodes what a server left bare (spaces, accents) without touching what
    /// it already encoded. Foundation would encode those parts twice.
    private static func encoded(_ href: String) -> String {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=".utf8)
        let bytes = Array(href.utf8)
        func isHex(_ i: Int) -> Bool { i < bytes.count && Character(UnicodeScalar(bytes[i])).isHexDigit }
        var result = ""
        for (i, byte) in bytes.enumerated() {
            if allowed.contains(byte) || (byte == 0x25 && isHex(i + 1) && isHex(i + 2)) {
                result.append(Character(UnicodeScalar(byte)))
            } else {
                result += "%" + (byte < 16 ? "0" : "") + String(byte, radix: 16, uppercase: true)
            }
        }
        return result
    }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        switch element.lowercased() {
        case "multistatus": sawListing = true
        case "response": current = Entry()
        case "collection": current?.isFolder = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch element.lowercased() {
        case "href" where current?.href.isEmpty == true: current?.href = value
        case "getcontentlength": if let size = Int64(value) { current?.size = size }
        case "getlastmodified": if !value.isEmpty { current?.modified = value }
        case "response":
            if let current { entries.append(current) }
            current = nil
        default: break
        }
    }
}

/// Runs the requests. Written with a delegate because it has to look at the
/// answer before the content arrives, and to follow redirects carefully.
private final class Transfers: NSObject, URLSessionDataDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    private struct Job {
        var onlyStatus: Int?
        var data = Data()
        var file: URL?
        var response: HTTPURLResponse?
        var isStopped = false
        var progress: (@Sendable (Int64) -> Void)?
        var finish: (Result<(Data, URL?, HTTPURLResponse), Error>) -> Void
    }

    private let host: String?
    private let lock = NSLock()
    private var jobs: [Int: Job] = [:]
    private lazy var session: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.urlCache = nil
        settings.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: settings, delegate: self, delegateQueue: nil)
    }()

    init(host: String?) {
        self.host = host
        super.init()
        _ = session
    }

    private func change(_ task: URLSessionTask, _ edit: (inout Job) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        if jobs[task.taskIdentifier] != nil { edit(&jobs[task.taskIdentifier]!) }
    }

    private func take(_ task: URLSessionTask) -> Job? {
        lock.lock()
        defer { lock.unlock() }
        return jobs.removeValue(forKey: task.taskIdentifier)
    }

    private func run(_ task: URLSessionTask, onlyStatus: Int? = nil, progress: (@Sendable (Int64) -> Void)? = nil) async throws -> (Data, URL?, HTTPURLResponse) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                jobs[task.taskIdentifier] = Job(onlyStatus: onlyStatus, progress: progress) { continuation.resume(with: $0) }
                lock.unlock()
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func data(for request: URLRequest, onlyStatus: Int? = nil) async throws -> (Data, HTTPURLResponse) {
        let (data, _, response) = try await run(session.dataTask(with: request), onlyStatus: onlyStatus)
        return (data, response)
    }

    func download(_ request: URLRequest, resuming: Data?, progress: @escaping @Sendable (Int64) -> Void) async throws -> (URL, HTTPURLResponse) {
        let task = resuming.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: request)
        let (_, file, response) = try await run(task, progress: progress)
        guard let file else { throw CloudError.unreachable }
        return (file, response)
    }

    // MARK: Delegate

    /// Services like TorBox pass downloads on to another server. The login must
    /// not go along, and the address it leads to has its own key.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        var next = request
        let original = task.originalRequest
        if let range = original?.value(forHTTPHeaderField: "Range") {
            next.setValue(range, forHTTPHeaderField: "Range")
            next.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        }
        let isSecure = request.url?.scheme == "https" || original?.url?.scheme == "http"
        if request.url?.host == host, isSecure {
            next.setValue(original?.value(forHTTPHeaderField: "Authorization"), forHTTPHeaderField: "Authorization")
        } else {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        var isWanted = true
        change(dataTask) { job in
            job.response = http
            // An error page, or a whole file where a part was asked for.
            let status = http?.statusCode ?? 0
            isWanted = job.onlyStatus.map { $0 == status } ?? (status < 400)
            job.isStopped = !isWanted
        }
        if !isWanted { dataTask.cancel() }
        completionHandler(isWanted ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        change(dataTask) { $0.data.append(data) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        var progress: (@Sendable (Int64) -> Void)?
        change(downloadTask) { progress = $0.progress }
        progress?(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The system deletes its file as soon as this returns.
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("cloud-\(UUID().uuidString)")
        let moved = (try? FileManager.default.moveItem(at: location, to: kept)) != nil
        change(downloadTask) { job in
            job.file = moved ? kept : nil
            job.response = downloadTask.response as? HTTPURLResponse
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let job = take(task) else { return }
        // Stopping early was our own choice, so the status is the answer.
        if let response = job.response ?? (task.response as? HTTPURLResponse),
           error == nil || job.isStopped {
            job.finish(.success((job.data, job.file, response)))
        } else if (error as? URLError)?.code == .cancelled {
            job.finish(.failure(CancellationError()))
        } else if task is URLSessionDownloadTask {
            let resume = (error as NSError?)?.userInfo["NSURLSessionDownloadTaskResumeData"] as? Data
            job.finish(.failure(WebDAVClient.Interrupted(resume: resume)))
        } else {
            job.finish(.failure(CloudError.unreachable))
        }
    }
}
