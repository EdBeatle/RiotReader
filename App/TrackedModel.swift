import SwiftUI

/// Follows how far you are in every tracked series, across Komga, Local and Cloud.
@MainActor
final class TrackedModel: ObservableObject {
    @Published private(set) var progress: [String: TrackedProgress] = [:]
    @Published private(set) var notes: TrackedNotes
    /// Every series on Komga, for choosing comics by hand.
    @Published private(set) var komgaSeries: [Series] = []

    private let app: AppModel
    private let releases: ReleaseModel
    private let file: URL
    private var updating: Task<Void, Never>?
    /// What the last answer from Komga was for, so going back a screen doesn't ask again.
    private var asked: (refresh: Int, ids: Set<String>, date: Date)?

    init(app: AppModel, releases: ReleaseModel) {
        self.app = app
        self.releases = releases
        file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("tracked.json")
        notes = TrackedNotes.load(file)
    }

    private func change(_ edit: (inout TrackedNotes) -> Void) {
        var copy = notes
        edit(&copy)
        guard copy != notes else { return }
        notes = copy
        copy.save(file)
    }

    // MARK: Updating

    /// Shows what is known on the iPad at once, then asks Komga.
    func update() {
        updating?.cancel()
        updating = Task {
            await count()
            await askKomga()
            guard !Task.isCancelled else { return }
            await count()
        }
    }

    /// Counts again from what's already loaded.
    func recount() { Task { await count() } }

    private func count() async {
        var notes = self.notes
        for (series, books) in notes.komga {
            var current: [Book] = []
            for book in books { current.append(await app.progress.current(book)) }
            notes.komga[series] = current
        }
        let tracked = releases.tracked, history = releases.history
        let local = app.comics.map(\.book) + app.cloudBooks + app.downloads.map(\.book)
        let result = await Task.detached(priority: .userInitiated) { [notes] in
            TrackedMatch.progress(tracked: tracked, releases: history, local: local, notes: notes)
        }.value
        guard !Task.isCancelled else { return }
        progress = result
    }

    /// Finds the tracked series on Komga and fetches their books.
    private func askKomga() async {
        guard let client = app.client, !releases.tracked.isEmpty else { return }
        let refresh = app.refresh, ids = Set(releases.tracked.map(\.id))
        if let asked, asked.refresh == refresh, asked.ids == ids, Date().timeIntervalSince(asked.date) < 300 { return }
        guard let all = try? await client.allSeries(), !Task.isCancelled else { return }
        komgaSeries = all.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        var wanted: [(tracked: String, series: String)] = []
        for tracked in releases.tracked {
            let links = notes.links[tracked.id]
            for series in all where links?.contains("komga:\(series.id)") ?? TrackedMatch.matches(series, tracked) {
                wanted.append((tracked.id, series.id))
            }
        }
        var found = Dictionary(uniqueKeysWithValues: releases.tracked.map { ($0.id, [Book]()) })
        for start in stride(from: 0, to: wanted.count, by: 4) {
            await withTaskGroup(of: (String, [Book]?).self) { group in
                for item in wanted[start..<min(start + 4, wanted.count)] {
                    group.addTask { (item.tracked, try? await client.allBooks(series: item.series)) }
                }
                for await (tracked, books) in group {
                    // Keep the old copies of a series that couldn't be read.
                    found[tracked]? += books ?? notes.komga[tracked] ?? []
                }
            }
            if Task.isCancelled { return }
        }
        change { $0.komga = found }
        asked = (refresh, ids, Date())
    }

    // MARK: Marking

    func mark(_ entries: [TrackedEntry], read: Bool) async {
        let ids = Set(entries.flatMap(\.copies).map(\.id))
        change { notes in
            // Show it at once, without waiting for Komga.
            for (series, books) in notes.komga {
                notes.komga[series] = books.map { book in
                    guard ids.contains(book.id) else { return book }
                    var book = book
                    book.readProgress = read ? ReadProgress(page: max(1, book.media.pagesCount), completed: true, lastModified: nil) : nil
                    return book
                }
            }
            for entry in entries {
                // With a copy, the mark belongs to the copy, so it reaches Komga.
                if read && entry.copies.isEmpty { notes.marked.insert(entry.id) } else { notes.marked.remove(entry.id) }
            }
        }
        await count()
        if read, let last = entries.filter({ $0.copies.isEmpty }).compactMap({ Int($0.number) }).max(),
           let series = releases.tracked.first(where: { $0.id == entries.first?.seriesID }), series.kind == .manga {
            app.onVolumeRead(series.name, last)
        }
        await app.mark(entries.flatMap(\.copies), read: read)
        await count()
    }

    /// The entries that count as read because of these comics.
    func readEntries(of books: Set<String>) async -> [String: [String]] {
        await count()
        var found: [String: [String]] = [:]
        for entry in progress.values.flatMap(\.entries) {
            for copy in entry.copies where books.contains(copy.id) && copy.readProgress?.completed == true {
                found[copy.id, default: []].append(entry.id)
            }
        }
        return found
    }

    /// Keeps entries read after the files behind them are deleted.
    func keepRead(_ entries: [String]) {
        change { $0.marked.formUnion(entries) }
        recount()
    }

    // MARK: Choosing comics

    func link(_ series: String, to sources: Set<String>?) {
        change { $0.links[series] = sources }
        asked = nil
        update()
    }

    /// What currently counts for a series, to start choosing from.
    func sources(of series: ReleaseSeries) -> Set<String> {
        if let chosen = notes.links[series.id] { return chosen }
        return Set(komgaSeries.filter { TrackedMatch.matches($0, series) }.map { "komga:\($0.id)" } + ["local:" + TrackedMatch.key(series.name)])
    }
}
