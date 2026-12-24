import SwiftUI
import UIKit

/// Keeps the screen on while anything needs it to be.
@MainActor
enum Awake {
    private static var reasons: Set<String> = []

    static func set(_ reason: String, _ isNeeded: Bool) {
        if isNeeded { reasons.insert(reason) } else { reasons.remove(reason) }
        UIApplication.shared.isIdleTimerDisabled = !reasons.isEmpty
    }
}

@MainActor
final class CloudModel: ObservableObject {
    struct Download {
        let item: CloudItem
        var done: Int64 = 0
        var isRunning = false
        /// Why it stopped; nil while waiting or running.
        var problem: String?
        var opensWhenDone: Bool

        var fraction: Double { item.size > 0 ? min(1, Double(done) / Double(item.size)) : 0 }
    }

    @Published private(set) var config: CloudConfig?
    @Published private(set) var downloads: [URL: Download] = [:] {
        didSet { Awake.set("cloud", downloads.values.contains { $0.problem == nil }) }
    }
    /// The comic whose list of pages is being fetched.
    @Published private(set) var opening: URL?
    @Published var message: String?

    private let app: AppModel
    private var client: WebDAVClient?
    private var tasks: [URL: Task<Void, Never>] = [:]
    private var resumeData: [URL: Data] = [:]
    private var queue: [URL] = []

    init(app: AppModel) {
        self.app = app
        if let saved = Logins.cloud.load() { use(saved) }
    }

    private func use(_ config: CloudConfig?) {
        self.config = config
        client = config.map(WebDAVClient.init(config:))
        let client = self.client
        Task {
            await app.local.connect(to: client)
            await app.syncLocal()
        }
    }

    /// Checks the login by listing the top folder before saving it.
    func signIn(_ config: CloudConfig) async throws {
        _ = try await WebDAVClient(config: config).list(config.address)
        Logins.cloud.save(config)
        use(config)
    }

    func signOut() {
        for task in tasks.values { task.cancel() }
        queue = []
        downloads = [:]
        resumeData = [:]
        Logins.cloud.delete()
        use(nil)
    }

    func list(_ folder: URL) async throws -> [CloudItem] {
        guard let client else { throw CloudError.unreachable }
        let items = try await client.list(folder)
        await app.local.offer(items)
        return items
    }

    // MARK: Opening

    func isOnIPad(_ item: CloudItem) -> Bool { app.comics.contains { $0.id == item.comicID } }

    /// Opens a comic right away where the file allows it, and downloads it
    /// first where it doesn't.
    func open(_ item: CloudItem) async {
        guard opening == nil else { return }
        if isOnIPad(item) || item.isStreamable {
            opening = item.url
            defer { opening = nil }
            do {
                _ = try await app.local.pages(item.comicID)
                await app.syncLocal()
                app.openBook = await app.local.book(item.comicID)
                return
            } catch let error as CloudError where error != .noPartialReads {
                message = error.localizedDescription
                return
            } catch is CancellationError {
                return
            } catch {
                // Not really a ZIP, or the server only sends whole files.
            }
        }
        download(item, thenOpen: true)
    }

    // MARK: Downloading

    func download(_ item: CloudItem, thenOpen: Bool = false) {
        guard !isOnIPad(item) else { return }
        if downloads[item.url] != nil, downloads[item.url]?.problem == nil {
            if thenOpen { downloads[item.url]?.opensWhenDone = true }
            return
        }
        // Only the comic tapped last opens by itself.
        if thenOpen { for key in downloads.keys { downloads[key]?.opensWhenDone = false } }
        downloads[item.url] = Download(item: item, done: downloads[item.url]?.done ?? 0, opensWhenDone: thenOpen)
        queue.append(item.url)
        startNext()
    }

    func cancel(_ item: CloudItem) {
        tasks[item.url]?.cancel()
        queue.removeAll { $0 == item.url }
        downloads[item.url] = nil
        resumeData[item.url] = nil
    }

    /// Picks up downloads that stopped when the app or the connection went away.
    func becameActive() {
        for (url, download) in downloads where download.problem != nil && resumeData[url] != nil {
            self.download(download.item, thenOpen: download.opensWhenDone)
        }
    }

    private func startNext() {
        guard let client else { return }
        while tasks.count < 2, !queue.isEmpty {
            let url = queue.removeFirst()
            guard let item = downloads[url]?.item, tasks[url] == nil else { continue }
            downloads[url]?.isRunning = true
            tasks[url] = Task {
                await run(item, client)
                tasks[url] = nil
                startNext()
            }
        }
    }

    private func run(_ item: CloudItem, _ client: WebDAVClient) async {
        let pace = Pace()
        var tries = 0
        while true {
            tries += 1
            let resume = resumeData.removeValue(forKey: item.url)
            do {
                let file = try await client.download(item.url, resuming: resume) { [weak self] bytes in
                    guard pace.isDue() else { return }
                    Task { @MainActor in self?.downloads[item.url]?.done = bytes }
                }
                let id = try await app.local.adopt(file, as: item)
                await app.scanLocal()
                let opens = downloads[item.url]?.opensWhenDone == true
                downloads[item.url] = nil
                if opens, app.openBook == nil { app.openBook = await app.local.book(id) }
                return
            } catch is CancellationError {
                downloads[item.url] = nil
                return
            } catch let error as WebDAVClient.Interrupted {
                resumeData[item.url] = error.resume
                if tries < 4 {
                    try? await Task.sleep(nanoseconds: UInt64(tries) * 2_000_000_000)
                    if Task.isCancelled {
                        downloads[item.url] = nil
                        return
                    }
                    continue
                }
                stop(item, "The connection was lost. Tap to continue.")
                return
            } catch {
                // The place to continue from may have expired; start over once.
                if resume != nil { continue }
                stop(item, error.localizedDescription)
                return
            }
        }
    }

    private func stop(_ item: CloudItem, _ problem: String) {
        downloads[item.url]?.isRunning = false
        downloads[item.url]?.problem = problem
    }
}

/// Limits progress updates to a few per second.
private final class Pace: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast

    func isDue() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard Date().timeIntervalSince(last) > 0.3 else { return false }
        last = Date()
        return true
    }
}
