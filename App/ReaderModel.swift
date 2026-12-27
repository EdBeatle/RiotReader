import SwiftUI

@MainActor
final class ReaderModel: ObservableObject {
    @Published private(set) var book: Book
    @Published private(set) var pages: [BookPage] = []
    @Published private(set) var spreads: [Spread] = []
    @Published private(set) var index = 0
    @Published private(set) var nextBook: Book?
    @Published private(set) var error: String?
    @Published var direction: Direction { didSet { SavedChoices.setDirection(direction, series: book.seriesId); rebuild() } }
    @Published var shifted: Bool { didSet { SavedChoices.setShifted(shifted, book: book.id); rebuild() } }
    @Published var atEnd = false

    /// Two pages side by side; decided by the view from the setting and rotation.
    var double = false { didSet { if double != oldValue { rebuild() } } }

    private let app: AppModel
    private var saveTask: Task<Void, Never>?
    private var lastSaved: Int?
    private var previews: Task<Void, Never>?
    /// The page the previews were last made around.
    private var previewed = 0

    init(book: Book, app: AppModel) {
        self.book = book
        self.app = app
        direction = SavedChoices.direction(series: book.seriesId)
        shifted = SavedChoices.isShifted(book: book.id)
    }

    var images: ImageLoader { app.images }
    var currentPage: Int { spreads.indices.contains(index) ? spreads[index].first : 1 }
    /// Whether a page is on screen, alone or as half of a pair.
    func isOpen(_ page: Int) -> Bool { spreads.indices.contains(index) && spreads[index].pages.contains(page) }

    func load() async {
        error = nil
        nextBook = nil
        atEnd = false
        let id = book.id
        if book.isLocal {
            await loadLocal(id)
            return
        }
        let saved = await app.store.download(id)
        var startAt = book.readProgress

        // Ask Komga for fresh details, but don't hold up a downloaded book.
        if let saved, saved.completed {
            // The copy on the iPad may be older than what you read elsewhere.
            if let fresh = await latestDetails(id), id == book.id {
                book = fresh
                startAt = fresh.readProgress
            }
            show(saved.pages, from: await resumePoint(startAt))
            await refreshDetails(id)
            return
        }
        guard let client = app.client else {
            error = KomgaError.unreachable.localizedDescription
            return
        }
        do {
            async let latest = client.book(id)
            async let list = client.pages(book: id)
            let (fresh, found) = try await (latest, list)
            guard id == book.id else { return }
            book = fresh
            startAt = fresh.readProgress
            guard !found.isEmpty else {
                error = "Komga has no pages for this book. It may still be analysing the file."
                return
            }
            show(found, from: await resumePoint(startAt))
            await refreshDetails(id)
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func loadLocal(_ id: String) async {
        // Opened from a shelf before the first scan finished.
        if await app.local.book(id) == nil { await app.scanLocal() }
        do {
            let found = try await app.local.pages(id)
            guard id == book.id else { return }
            if let current = await app.local.book(id) { book = current }
            let progress = book.readProgress
            show(found, from: progress.map { $0.completed ? 1 : $0.page } ?? 1)
            nextBook = await app.local.nextBook(after: id)
        } catch {
            if id == book.id { self.error = error.localizedDescription }
        }
    }

    /// Gives up after two seconds, so downloads open quickly when offline.
    private func latestDetails(_ id: String) async -> Book? {
        guard let client = app.client else { return nil }
        return await withTaskGroup(of: Book?.self) { group in
            group.addTask { try? await client.book(id) }
            group.addTask {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Progress still waiting on this iPad is newer than what the server has.
    private func resumePoint(_ progress: ReadProgress?) async -> Int {
        if let waiting = await app.progress.entry(for: book.id) { return waiting.completed ? 1 : waiting.page }
        guard let progress, !progress.completed else { return 1 }
        return progress.page
    }

    private func show(_ pages: [BookPage], from page: Int) {
        self.pages = pages
        lastSaved = nil
        spreads = build()
        index = SpreadBuilder.index(of: page, in: spreads)
        preparePreviews()
    }

    /// Makes small previews ahead of time, nearest pages first. For books that
    /// are only on the server, all of them only once the strip is open.
    func preparePreviews(whole: Bool = false) {
        guard !pages.isEmpty else { return }
        previews?.cancel()
        previewed = currentPage
        let images = self.images, book = self.book, page = currentPage, count = pages.count
        previews = Task.detached(priority: .utility) {
            await images.preparePreviews(book: book, around: page, count: count, whole: whole)
        }
    }

    private func refreshDetails(_ id: String) async {
        guard let client = app.client else { return }
        if let series = try? await client.seriesDetail(book.seriesId), id == book.id {
            SavedChoices.setKomgaDirection(series.metadata.readingDirection, series: series.id)
            let wanted = SavedChoices.direction(series: series.id)
            if wanted != direction { applyKomgaDirection(wanted) }
        }
        let next = try? await client.nextBook(after: id)
        if id == book.id { nextBook = next }
    }

    /// Setting `direction` stores it as your own choice, which this is not.
    private func applyKomgaDirection(_ value: Direction) {
        let series = book.seriesId
        direction = value
        SavedChoices.clearDirection(series: series)
    }

    private func build() -> [Spread] {
        SpreadBuilder.build(pages: pages, double: double && direction != .vertical, shifted: shifted)
    }

    private func rebuild() {
        guard !pages.isEmpty else { return }
        let page = currentPage
        spreads = build()
        index = SpreadBuilder.index(of: page, in: spreads)
    }

    /// Comics read from the cloud don't list page sizes, so wide pages are
    /// noticed as they load, usually two pages before you reach them.
    func learned(page: Int, size: CGSize) {
        guard pages.indices.contains(page - 1), pages[page - 1].width == nil, size.width > size.height,
              direction != .vertical else { return }
        pages[page - 1] = BookPage(number: page, mediaType: pages[page - 1].mediaType, width: Int(size.width), height: Int(size.height))
        rebuild()
    }

    // MARK: Moving

    func moved(to newIndex: Int) {
        guard spreads.indices.contains(newIndex) else { return }
        index = newIndex
        atEnd = false
        scheduleSave()
        if !book.isLocal, abs(currentPage - previewed) > 15 { preparePreviews() }
    }

    /// Turning past the last page counts it as read, even in a one-page book.
    func reachedEnd() {
        atEnd = true
        scheduleSave()
    }

    func jump(toPage page: Int) { moved(to: SpreadBuilder.index(of: page, in: spreads)) }

    func openNext() async {
        guard let next = nextBook else { return }
        await saveNow()
        previews?.cancel()
        pages = []
        spreads = []
        index = 0
        book = next
        shifted = SavedChoices.isShifted(book: next.id)
        await load()
    }

    // MARK: Saving

    private func scheduleSave() {
        guard spreads.indices.contains(index) else { return }
        let page = spreads[index].last
        guard page != lastSaved else { return }
        lastSaved = page
        let id = book.id, finished = page >= pages.count
        if finished { app.onFinished([book]) }
        saveTask?.cancel()
        saveTask = Task { [app] in
            if id.hasPrefix(LocalLibrary.localPrefix) {
                await app.local.setProgress(id, page: page, completed: finished)
                return
            }
            // On disk right away; sent to Komga once page turning pauses.
            await app.progress.record(book: id, page: page, completed: finished)
            await app.store.setProgress(book: id, page: page, completed: finished)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, let client = app.client else { return }
            await app.progress.flush(using: client, checkServer: false)
        }
    }

    func saveNow() async {
        saveTask?.cancel()
        if let client = app.client { await app.progress.flush(using: client, checkServer: false) }
    }

    func close() async {
        previews?.cancel()
        await saveNow()
        app.progressChanged()
    }
}
