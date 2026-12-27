import SwiftUI
import UIKit

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var config: ServerConfig?
    @Published private(set) var libraries: [Library] = []
    @Published private(set) var connectionError: String?
    @Published private(set) var downloads: [PageStore.Download] = []
    /// Books being downloaded, from 0 to 1.
    @Published private(set) var downloading: [String: Double] = [:] {
        didSet { Awake.set("komga", !downloading.isEmpty) }
    }
    @Published private(set) var downloadError: String?
    /// Goes up when read progress changes, so visible lists reload.
    @Published private(set) var refresh = 0
    @Published var openBook: Book?
    /// Called when books are finished or marked as read, for AniList.
    var onFinished: ([Book]) -> Void = { _ in }
    /// The same for a volume you don't have here: its series and number.
    var onVolumeRead: (String, Int) -> Void = { _, _ in }

    let store: PageStore
    let progress: ProgressSync
    let local: LocalLibrary
    @Published private(set) var comics: [LocalComic] = []
    /// Comics opened from the cloud without downloading them.
    @Published private(set) var cloudBooks: [Book] = []
    @Published private(set) var folders: [LocalSource] = []
    @Published private(set) var brokenFolders: Set<String> = []
    @Published private(set) var adding = false
    @Published var localMessage: String?
    private(set) var client: KomgaClient?
    private(set) var images: ImageLoader
    private var downloadTasks: [String: Task<Void, Never>] = [:]
    private var downloadQueue: [Book] = []

    init() {
        let files = FileManager.default
        let caches = files.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? files.createDirectory(at: support, withIntermediateDirectories: true)
        store = PageStore(cache: caches.appendingPathComponent("Pages"),
                          downloads: support.appendingPathComponent("Downloads"))
        progress = ProgressSync(file: support.appendingPathComponent("progress.json"))
        let documents = files.urls(for: .documentDirectory, in: .userDomainMask)[0]
        local = LocalLibrary(file: support.appendingPathComponent("local.json"),
                             importFolder: documents.appendingPathComponent("Comics"))
        images = ImageLoader(client: nil, store: store, local: local)
        if let saved = Logins.komga.load() { use(saved) }
        Task { await reloadDownloads() }
    }

    // MARK: Connection

    private func use(_ config: ServerConfig) {
        let client = KomgaClient(config: config)
        self.config = config
        self.client = client
        images = ImageLoader(client: client, store: store, local: local)
    }

    /// Checks the details before saving them, so a typo never locks you out.
    func signIn(_ config: ServerConfig) async throws {
        try await KomgaClient(config: config).connect()
        Logins.komga.save(config)
        use(config)
        await reload()
    }

    func signOut() {
        for task in downloadTasks.values { task.cancel() }
        downloadQueue = []
        Logins.komga.delete()
        config = nil
        client = nil
        libraries = []
        images = ImageLoader(client: nil, store: store, local: local)
    }

    func reload() async {
        guard let client else { return }
        do {
            libraries = try await client.libraries()
            connectionError = nil
            await progress.flush(using: client)
            refresh += 1
            await resumeDownloads()
        } catch is CancellationError {
        } catch {
            connectionError = error.localizedDescription
        }
    }

    func becameActive() {
        Task { await scanLocal() }
        Task { await reload() }
    }

    /// Asks iPadOS for a few extra seconds so the last page turn is not lost.
    func flushInBackground() {
        guard let client else { return }
        let extraTime = BackgroundTime()
        Task {
            await progress.flush(using: client, checkServer: false)
            extraTime.end()
        }
    }

    // MARK: Read state

    func progressChanged() {
        Task {
            await syncLocal()
            refresh += 1
        }
    }

    /// Marks are queued like page turns, so they also work without a connection.
    func mark(_ book: Book, read: Bool) async {
        if read { onFinished([book]) }
        if book.isLocal {
            if read {
                await local.setProgress(book.id, page: max(1, book.media.pagesCount), completed: true)
            } else {
                await local.clearProgress(book.id)
            }
            await syncLocal()
            refresh += 1
            return
        }
        if read {
            await progress.record(book: book.id, page: book.media.pagesCount, completed: true)
        } else {
            await progress.markUnread(book: book.id)
        }
        await store.setRead(book: book.id, read: read)
        await sendMarks()
    }

    func mark(_ series: Series, read: Bool) async {
        if read { finished([series]) }
        await progress.mark(series: series.id, read: read)
        for item in downloads where item.book.seriesId == series.id {
            await store.setRead(book: item.id, read: read)
        }
        await sendMarks()
    }

    /// Marks several at once and sends them to Komga together.
    func mark(_ books: [Book], series: [Series] = [], read: Bool) async {
        guard !books.isEmpty || !series.isEmpty else { return }
        if read {
            if !books.isEmpty { onFinished(books) }
            finished(series)
        }
        // Whole series first, so that single books inside them keep the last word.
        for item in series {
            await progress.mark(series: item.id, read: read)
            for download in downloads where download.book.seriesId == item.id {
                await store.setRead(book: download.id, read: read)
            }
        }
        for book in books {
            switch (book.isLocal, read) {
            case (true, true): await local.setProgress(book.id, page: max(1, book.media.pagesCount), completed: true)
            case (true, false): await local.clearProgress(book.id)
            case (false, true): await progress.record(book: book.id, page: book.media.pagesCount, completed: true)
            case (false, false): await progress.markUnread(book: book.id)
            }
            if !book.isLocal { await store.setRead(book: book.id, read: read) }
        }
        await syncLocal()
        await sendMarks()
    }

    private func finished(_ series: [Series]) {
        guard let client, !series.isEmpty else { return }
        Task {
            for item in series { if let books = try? await client.allBooks(series: item.id) { onFinished(books) } }
        }
    }

    /// The names of a book's pages inside its file, or none if they can't be had.
    func pageNames(_ book: Book) async -> [String] {
        if book.isLocal { return await local.pageNames(book.id) }
        if let client, let pages = try? await client.pages(book: book.id) { return pages.compactMap(\.fileName) }
        return await store.download(book.id)?.pages.compactMap(\.fileName) ?? []
    }

    private func sendMarks() async {
        if let client { await progress.flush(using: client, checkServer: false) }
        await reloadDownloads()
        refresh += 1
    }

    // MARK: Local comics

    func syncLocal() async {
        comics = await local.comics()
        cloudBooks = await local.cloudBooks()
    }

    func scanLocal() async {
        _ = await local.scan()
        await syncLocal()
        folders = await local.sources
        brokenFolders = await local.unreachable()
    }

    func add(_ urls: [URL]) async {
        adding = true
        var imported = 0
        var problems: [String] = []
        for url in urls {
            do {
                if case .imported(let count) = try await local.add(url) { imported += count }
            } catch {
                problems.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        await scanLocal()
        adding = false
        if !problems.isEmpty {
            localMessage = problems.prefix(5).joined(separator: "\n")
        } else if imported == 0, urls.allSatisfy({ url in !comics.contains { $0.url.path.contains(url.lastPathComponent) } }) {
            localMessage = "No comics found there. Riot Reader looks for CBZ, CBR, CB7, CBT, ZIP, RAR and PDF files, including in subfolders."
        }
    }

    func unlink(_ id: String) async {
        await local.unlink(id)
        await scanLocal()
    }

    // MARK: Downloads

    func isDownloaded(_ id: String) -> Bool { downloads.contains { $0.id == id && $0.completed } }

    func reloadDownloads() async { downloads = await store.allDownloads() }

    func download(_ book: Book) {
        guard !isDownloaded(book.id), downloading[book.id] == nil, book.isReadable, !book.isLocal else { return }
        downloading[book.id] = 0
        downloadQueue.append(book)
        startNextDownload()
    }

    func deleteDownload(_ id: String) {
        downloadTasks[id]?.cancel()
        downloadQueue.removeAll { $0.id == id }
        downloading[id] = nil
        Task {
            await store.deleteDownload(id)
            await reloadDownloads()
        }
    }

    private func resumeDownloads() async {
        await reloadDownloads()
        for item in downloads where !item.completed { download(item.book) }
    }

    /// One book at a time, so the Pi stays responsive for reading.
    private func startNextDownload() {
        guard downloadTasks.isEmpty, !downloadQueue.isEmpty, let client else { return }
        let book = downloadQueue.removeFirst()
        downloadTasks[book.id] = Task {
            do {
                try await fetchAll(book, client)
                downloadError = nil
            } catch is CancellationError {
            } catch {
                // The pages already saved are kept; the next connection resumes.
                if !Task.isCancelled { downloadError = "\(book.title): \(error.localizedDescription)" }
            }
            downloading[book.id] = nil
            downloadTasks[book.id] = nil
            await reloadDownloads()
            startNextDownload()
        }
    }

    private func fetchAll(_ book: Book, _ client: KomgaClient) async throws {
        let store = self.store
        let pages = try await client.pages(book: book.id)
        var entry = PageStore.Download(book: book, pages: pages, completed: false)
        try Task.checkCancellation()
        try await store.save(entry)
        await reloadDownloads()
        if let cover = try? await client.thumbnail(.book(id: book.id, version: nil)) {
            try? await store.savePage(cover, book: book.id, page: 0)
        }
        var done = 0
        for start in stride(from: 0, to: pages.count, by: 3) {
            try Task.checkCancellation()
            let batch = pages[start..<min(start + 3, pages.count)]
            try await withThrowingTaskGroup(of: Void.self) { group in
                for page in batch {
                    group.addTask {
                        if await store.hasPage(book: book.id, page: page.number) { return }
                        let data = try await client.pageImage(book: book.id, page: page.number)
                        try await store.savePage(data, book: book.id, page: page.number)
                    }
                }
                try await group.waitForAll()
            }
            done += batch.count
            downloading[book.id] = Double(done) / Double(max(1, pages.count))
        }
        try Task.checkCancellation()
        entry.completed = true
        try await store.save(entry)
    }
}

@MainActor
private final class BackgroundTime {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    init() {
        identifier = UIApplication.shared.beginBackgroundTask { [weak self] in
            Task { @MainActor in self?.end() }
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
