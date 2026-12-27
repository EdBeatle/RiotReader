import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum TorrentError: LocalizedError, Equatable {
    case nothingFound, badMagnet, notTorrent, damaged, tooBig, webPage, unreachable, server(Int)

    var errorDescription: String? {
        switch self {
        case .nothingFound: return "There's no magnet or torrent link in that. A magnet starts with “magnet:?”."
        case .badMagnet: return "This magnet link is incomplete. Copy all of it and try again."
        case .notTorrent: return "This isn't a torrent file."
        case .damaged: return "This torrent file is damaged or incomplete."
        case .tooBig: return "This file is too big to be a torrent file."
        case .webPage: return "That link opens a web page, not a torrent file. Use the link of the torrent itself."
        case .unreachable: return "The link can't be reached. Check your internet connection."
        case .server(let code): return "The site didn't give out the torrent file (error \(code)). It may need you to sign in: download the file there and share it instead."
        }
    }
}

/// Something that may be a torrent, before it has been looked at.
enum TorrentInput: Equatable, Sendable {
    case magnet(String)
    case link(URL)
    case file(Data)

    /// Finds a magnet or a web address in pasted text.
    static func find(in text: String) throws -> TorrentInput {
        if let found = text.firstMatch(of: #/magnet:\?[^\s"'<>]+/#.ignoresCase()) {
            return .magnet(String(found.0).replacingOccurrences(of: "&amp;", with: "&"))
        }
        if let found = text.firstMatch(of: #/https?://[^\s"'<>]+/#.ignoresCase()), let url = URL(string: String(found.0)), url.host != nil {
            return .link(url)
        }
        throw TorrentError.nothingFound
    }

    /// For what other apps hand over: a file, a magnet or a web address.
    static func read(_ url: URL) throws -> TorrentInput {
        guard url.isFileURL else { return try find(in: url.absoluteString) }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= TorrentImporter.limit else { throw TorrentError.tooBig }
        return .file(try Data(contentsOf: url))
    }
}

/// A torrent that has been checked and is ready to be shown and submitted.
struct TorrentImport: Equatable, Sendable {
    enum Payload: Equatable, Sendable {
        case magnet(String)
        case file(Data)
    }

    let payload: Payload
    /// Lowercase hex, however it was written.
    let hash: String?
    var name: String?
    var size: Int64?
    var files: [TorrentFile.Entry] = []
    var isPrivate = false
    var trackers = 0

    var title: String { name ?? "Unnamed torrent" }

    init(magnet text: String) throws {
        guard text.count <= 60_000, let start = text.range(of: "magnet:?", options: [.caseInsensitive, .anchored]) else { throw TorrentError.badMagnet }
        var hash: String?, isNew = false, trackers: Set<String> = []
        for part in text[start.upperBound...].split(separator: "&") {
            let pair = part.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let value = String(pair[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(pair[1])
            // Repeated keys may be numbered, as in "xt.1".
            switch pair[0].lowercased().split(separator: ".").first {
            case "xt":
                let lower = value.lowercased()
                if lower.hasPrefix("urn:btih:") {
                    guard let found = Self.hash(String(value.dropFirst(9))) else { throw TorrentError.badMagnet }
                    hash = hash ?? found
                } else if lower.hasPrefix("urn:btmh:1220"), lower.dropFirst(13).count == 64, lower.dropFirst(13).allSatisfy(\.isHexDigit) {
                    isNew = true
                }
            case "dn":
                let clean = TorrentText.clean(value)
                if name == nil, !clean.isEmpty { name = clean }
            case "xl": size = Int64(value).flatMap { $0 > 0 ? $0 : nil }
            case "tr": trackers.insert(value)
            default: break
            }
        }
        guard hash != nil || isNew else { throw TorrentError.badMagnet }
        self.hash = hash
        self.trackers = trackers.count
        payload = .magnet(text)
    }

    init(file data: Data) throws {
        let file = try TorrentFile(data)
        payload = .file(data)
        hash = file.hash
        name = file.name
        size = file.size
        files = file.files
        isPrivate = file.isPrivate
        trackers = file.trackers
    }

    /// Accepts both ways of writing it: 40 hex digits, or 32 letters and digits.
    static func hash(_ text: String) -> String? {
        if text.count == 40, text.allSatisfy({ $0.isASCII && $0.isHexDigit }) { return text.lowercased() }
        guard text.count == 32 else { return nil }
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var bits: UInt64 = 0, held = 0, bytes: [UInt8] = []
        for letter in text.uppercased() {
            guard let value = alphabet.firstIndex(of: letter) else { return nil }
            bits = (bits << 5 | UInt64(value)) & 0xFFFF
            held += 5
            if held >= 8 {
                held -= 8
                bytes.append(UInt8(truncatingIfNeeded: bits >> UInt64(held)))
            }
        }
        return bytes.count == 20 ? bytes.map { String(format: "%02x", $0) }.joined() : nil
    }
}

/// Turns any input into a checked torrent. It knows nothing about particular
/// websites: a link has to lead to a torrent file or a magnet by itself.
enum TorrentImporter {
    static let limit = 10_000_000

    static func load(_ input: TorrentInput) async throws -> TorrentImport {
        switch input {
        case .magnet(let text): return try TorrentImport(magnet: text)
        case .file(let data):
            guard data.count <= limit else { throw TorrentError.tooBig }
            return try TorrentImport(file: data)
        case .link(let url):
            switch try await TorrentFetch().fetch(url) {
            case .magnet(let text): return try TorrentImport(magnet: text)
            case .file(let data):
                do {
                    return try TorrentImport(file: data)
                } catch TorrentError.notTorrent {
                    throw Self.isPage(data) ? TorrentError.webPage : TorrentError.notTorrent
                }
            }
        }
    }

    private static func isPage(_ data: Data) -> Bool {
        let start = String(decoding: data.prefix(1000), as: UTF8.self).lowercased()
        return start.contains("<html") || start.contains("<!doctype html")
    }
}

/// Downloads one small file, and notices when the link leads to a magnet.
private final class TorrentFetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<TorrentImport.Payload, Error>?
    private var task: URLSessionDataTask?
    private var data = Data()

    func fetch(_ url: URL) async throws -> TorrentImport.Payload {
        let setup = URLSessionConfiguration.ephemeral
        setup.timeoutIntervalForRequest = 20
        setup.timeoutIntervalForResource = 60
        let session = URLSession(configuration: setup, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("RiotReader", forHTTPHeaderField: "User-Agent")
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

    /// Only the first result counts.
    private func finish(_ result: Result<TorrentImport.Payload, Error>) {
        let (continuation, task) = lock.withLock {
            defer { waiting = nil }
            return (waiting, self.task)
        }
        guard let continuation else { return }
        continuation.resume(with: result)
        task?.cancel()
    }

    private func isMagnet(_ text: String?) -> Bool { text?.lowercased().hasPrefix("magnet:") == true }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let target = response.value(forHTTPHeaderField: "Location") ?? request.url?.absoluteString
        if isMagnet(target) {
            completionHandler(nil)
            finish(.success(.magnet(target ?? "")))
        } else {
            completionHandler(request)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        let code = http?.statusCode ?? 0, target = http?.value(forHTTPHeaderField: "Location")
        if (300..<400).contains(code), isMagnet(target) {
            completionHandler(.cancel)
            finish(.success(.magnet(target ?? "")))
        } else if !(200..<300).contains(code) {
            completionHandler(.cancel)
            finish(.failure(TorrentError.server(code)))
        } else if response.expectedContentLength > Int64(TorrentImporter.limit) {
            completionHandler(.cancel)
            finish(.failure(TorrentError.tooBig))
        } else {
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive part: Data) {
        let count = lock.withLock {
            data.append(part)
            return data.count
        }
        if count > TorrentImporter.limit { finish(.failure(TorrentError.tooBig)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            // A redirect to a magnet can also show up as an address it can't open.
            let failed = (error as NSError).userInfo[NSURLErrorFailingURLStringErrorKey] as? String
            finish(isMagnet(failed) ? .success(.magnet(failed ?? "")) : .failure(TorrentError.unreachable))
        } else {
            finish(.success(.file(lock.withLock { data })))
        }
    }
}
