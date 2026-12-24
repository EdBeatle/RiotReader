import SwiftUI

@MainActor
final class Shelves: ObservableObject {
    @Published private(set) var data: ShelfData
    private let file: ShelfFile

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        file = ShelfFile(url: support.appendingPathComponent("shelves.json"))
        data = file.load()
    }

    private func change(_ edit: (inout ShelfData) -> Void) {
        var copy = data
        edit(&copy)
        guard copy != data else { return }
        data = copy
        file.save(copy)
    }

    func isFavorite(_ item: SavedItem) -> Bool { data.favorites.contains { $0.id == item.id } }
    func isListed(_ item: SavedItem) -> Bool { data.readingList.contains { $0.id == item.id } }
    func toggleFavorite(_ item: SavedItem) { change { ShelfData.toggle(item, in: &$0.favorites) } }
    func toggleListed(_ item: SavedItem) { change { ShelfData.toggle(item, in: &$0.readingList) } }
    func moveListed(_ from: IndexSet, _ to: Int) { change { $0.readingList.move(fromOffsets: from, toOffset: to) } }
    func removeListed(_ at: IndexSet) { change { $0.readingList.remove(atOffsets: at) } }

    func finishDay(_ book: String) -> Day? { data.finished[book]?.day }
    func setFinished(_ book: Book, on day: Day?) {
        change { $0.finished[book.id] = day.map { FinishedComic(book: book, day: $0) } }
    }

    /// Picks up new covers, titles and read states for what's on the shelves.
    func refresh(using model: AppModel) async {
        let everything = Set(data.favorites + data.readingList)
        let local = Dictionary((model.comics.map(\.book) + model.cloudBooks).map { ("book-\($0.id)", SavedItem.book($0)) }, uniquingKeysWith: { a, _ in a })
        change { $0.update(with: Array(local.values)) }
        guard let client = model.client else { return }
        let items = everything.filter { if case .book(let book) = $0 { return !book.isLocal } else { return true } }.map { $0 }
        var fresh: [SavedItem] = []
        for start in stride(from: 0, to: items.count, by: 6) {
            await withTaskGroup(of: SavedItem?.self) { group in
                for item in items[start..<min(start + 6, items.count)] {
                    group.addTask {
                        switch item {
                        case .series(let series): return (try? await client.seriesDetail(series.id)).map(SavedItem.series)
                        case .book(let book): return (try? await client.book(book.id)).map(SavedItem.book)
                        }
                    }
                }
                for await result in group { if let result { fresh.append(result) } }
            }
            if fresh.isEmpty || Task.isCancelled { return }     // offline: keep the saved copies
        }
        change { $0.update(with: fresh) }
    }
}

/// The favorite and reading list entries in every touch-and-hold menu.
struct ShelfButtons: View {
    let item: SavedItem
    @EnvironmentObject private var shelves: Shelves
    @EnvironmentObject private var releases: ReleaseModel

    private var seriesName: String {
        switch item {
        case .series(let series): return series.title
        case .book(let book): return book.seriesTitle ?? book.title
        }
    }

    var body: some View {
        Button { releases.find(seriesName) } label: { Label("Track releases", systemImage: "bell") }
        Button { shelves.toggleFavorite(item) } label: {
            Label(shelves.isFavorite(item) ? "Remove from Favorites" : "Add to Favorites",
                  systemImage: shelves.isFavorite(item) ? "heart.slash" : "heart")
        }
        Button { shelves.toggleListed(item) } label: {
            Label(shelves.isListed(item) ? "Remove from Reading List" : "Add to Reading List",
                  systemImage: shelves.isListed(item) ? "bookmark.slash" : "bookmark")
        }
    }
}

struct FavoritesView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var shelves: Shelves

    var body: some View {
        ScrollView {
            CoverGrid {
                ForEach(shelves.data.favorites) { item in
                    switch item {
                    case .series(let series):
                        NavigationLink(value: series) { SeriesCard(series: series) }.buttonStyle(.plain)
                    case .book(let book):
                        BookCard(book: book, showsSeries: true)
                    }
                }
            }
        }
        .overlay {
            if shelves.data.favorites.isEmpty {
                Notice(title: "No favorites yet", icon: "heart",
                       message: "Touch and hold a series or a book, then choose Add to Favorites.")
            }
        }
        .navigationTitle("Favorites")
        .task(id: model.refresh) { await shelves.refresh(using: model) }
    }
}

struct ReadingListView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var shelves: Shelves
    @Environment(\.theme) private var theme

    var body: some View {
        List {
            ForEach(shelves.data.readingList) { item in
                row(item).listRowBackground(theme.surface)
            }
            .onMove { shelves.moveListed($0, $1) }
            .onDelete { shelves.removeListed($0) }
        }
        .scrollContentBackground(.hidden)
        .overlay {
            if shelves.data.readingList.isEmpty {
                Notice(title: "Your reading list is empty", icon: "bookmark",
                       message: "Touch and hold a series or a book, then choose Add to Reading List.")
            }
        }
        .navigationTitle("Reading List")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                EditButton().disabled(shelves.data.readingList.isEmpty)
            }
        }
        .task(id: model.refresh) { await shelves.refresh(using: model) }
    }

    @ViewBuilder private func row(_ item: SavedItem) -> some View {
        switch item {
        case .series(let series):
            NavigationLink(value: series) {
                ComicRow(cover: .series(id: series.id, version: series.lastModified), title: series.title,
                         detail: series.remaining == 0 ? "Finished" : "\(series.remaining) of \(series.booksCount) left to read")
            }
        case .book(let book):
            Button { if book.isReadable { model.openBook = book } } label: {
                ComicRow(cover: .book(id: book.id, version: book.lastModified), title: book.title,
                         detail: [book.seriesLine, state(of: book)].compactMap { $0 }.joined(separator: " · "))
            }
        }
    }

    private func state(of book: Book) -> String {
        guard let progress = book.readProgress else { return "\(book.media.pagesCount) pages" }
        return progress.completed ? "Finished" : "Page \(progress.page) of \(book.media.pagesCount)"
    }
}

/// A small cover with two lines of text, for lists.
struct ComicRow: View {
    let cover: ThumbnailItem
    let title: String
    let detail: String
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 14) {
            CoverImage(item: cover).frame(width: 50)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).foregroundStyle(theme.text).lineLimit(2)
                Text(detail).font(.subheadline).foregroundStyle(theme.secondary).lineLimit(1)
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }
}
