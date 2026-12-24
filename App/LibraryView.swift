import SwiftUI

struct LibraryView: View {
    enum Tab: String, CaseIterable { case series = "Series", folders = "Folders", collections = "Collections" }
    enum Order: String, CaseIterable {
        case title = "Title", added = "Recently added", updated = "Recently updated"
        var komgaValue: String {
            switch self {
            case .title: return "metadata.titleSort,asc"
            case .added: return "createdDate,desc"
            case .updated: return "lastModifiedDate,desc"
            }
        }
    }

    let library: Library
    @EnvironmentObject private var model: AppModel
    @AppStorage("libraryTab") private var tab = Tab.series
    @AppStorage("libraryOrder") private var order = Order.title
    @State private var filter = ReadFilter.all

    var body: some View {
        Group {
            switch tab {
            case .series: SeriesList(library: library, order: order, filter: filter)
            case .folders: LibraryFolders(library: library)
            case .collections: LibraryCollections(library: library)
            }
        }
        .navigationTitle(library.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 320)
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Sort", selection: $order) {
                        ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Show", selection: $filter) {
                        Text("Everything").tag(ReadFilter.all)
                        Text("Unread").tag(ReadFilter.unread)
                        Text("In progress").tag(ReadFilter.inProgress)
                        Text("Read").tag(ReadFilter.read)
                    }
                } label: {
                    Label("Sort and filter", systemImage: "line.3.horizontal.decrease.circle")
                }
                .disabled(tab != .series)
            }
        }
    }
}

struct SeriesList: View {
    struct Request: Hashable { var order: LibraryView.Order; var filter: ReadFilter; var refresh: Int }

    let library: Library
    let order: LibraryView.Order
    let filter: ReadFilter
    @EnvironmentObject private var model: AppModel
    @State private var items: [Series] = []
    @State private var nextPage: Int?
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        ScrollView {
            CoverGrid {
                ForEach(items) { series in
                    SeriesLink(series: series) { SeriesCard(series: series) }
                        .buttonStyle(.plain)
                        .onAppear { if series.id == items.last?.id { Task { await loadMore() } } }
                }
            }
        }
        .toolbar { ToolbarItem(placement: .primaryAction) { SelectButton(items: items.map(Pick.series)) } }
        .overlay {
            if items.isEmpty {
                if let error {
                    Notice(title: "Couldn't load", icon: "wifi.slash", message: error) { Task { await load() } }
                } else if loading {
                    ProgressView()
                } else {
                    Notice(title: "Nothing to show", icon: "books.vertical", message: "No series match this filter.")
                }
            }
        }
        .task(id: Request(order: order, filter: filter, refresh: model.refresh)) { await load() }
    }

    private func load() async {
        guard let client = model.client else { return }
        loading = true
        do {
            // Reload as many as were showing, so the scroll position survives.
            let size = max(60, items.count)
            let page = try await client.series(library: library.id, filter: filter, sort: order.komgaValue, size: size)
            items = page.content
            nextPage = page.last ?? true ? nil : size / 60
            error = nil
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func loadMore() async {
        guard let client = model.client, let number = nextPage else { return }
        nextPage = nil
        do {
            let page = try await client.series(library: library.id, filter: filter, sort: order.komgaValue, page: number)
            let known = Set(items.map(\.id))
            items += page.content.filter { !known.contains($0.id) }
            nextPage = page.last ?? true ? nil : number + 1
        } catch {
            nextPage = number
        }
    }
}

struct LibraryFolders: View {
    let library: Library
    @EnvironmentObject private var model: AppModel
    @State private var tree: FolderNode?
    @State private var loaded = false
    @State private var error: String?

    var body: some View {
        Group {
            if let tree {
                FolderContents(folder: tree)
            } else if let error {
                Notice(title: "Couldn't load", icon: "wifi.slash", message: error) { Task { await load() } }
            } else if loaded {
                Notice(title: "Folders aren't available", icon: "folder",
                       message: "Komga only shares folder paths with admin accounts. Sign in with an API key from an admin account to see them.")
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: model.refresh) { await load() }
    }

    private func load() async {
        guard let client = model.client else { return }
        do {
            tree = FolderNode.build(library: library, series: try await client.allSeries(library: library.id))
            error = nil
            loaded = true
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct FolderView: View {
    let folder: FolderNode
    @Environment(\.theme) private var theme

    var body: some View {
        FolderContents(folder: folder).background { Backdrop() }.navigationTitle(folder.name)
    }
}

struct FolderContents: View {
    let folder: FolderNode
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            CoverGrid {
                ForEach(folder.folders) { child in
                    NavigationLink(value: child) { card(child) }.buttonStyle(.plain)
                }
                ForEach(folder.series) { series in
                    SeriesLink(series: series) { SeriesCard(series: series) }.buttonStyle(.plain)
                }
            }
        }
        .toolbar { ToolbarItem(placement: .primaryAction) { SelectButton(items: folder.series.map(Pick.series)) } }
    }

    private func card(_ child: FolderNode) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let cover = child.coverSeries {
                CoverImage(item: .series(id: cover.id, version: cover.lastModified))
                    .overlay(alignment: .bottomLeading) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(theme.accent)
                            .padding(8)
                            .background(theme.background, in: RoundedRectangle(cornerRadius: 6))
                            .padding(6)
                    }
            }
            Text(child.name).font(.subheadline.weight(.medium)).lineLimit(2)
            Text("\(child.seriesCount) series").font(.caption).foregroundStyle(theme.secondary)
        }
        .foregroundStyle(theme.text)
        .contentShape(Rectangle())
    }
}

struct LibraryCollections: View {
    let library: Library
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    @State private var items: [SeriesCollection] = []
    @State private var loaded = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            CoverGrid {
                ForEach(items) { collection in
                    NavigationLink(value: collection) {
                        VStack(alignment: .leading, spacing: 4) {
                            CoverImage(item: .series(id: collection.seriesIds.first ?? "", version: nil))
                            Text(collection.name).font(.subheadline.weight(.medium)).lineLimit(2)
                            Text("\(collection.seriesIds.count) series").font(.caption).foregroundStyle(theme.secondary)
                        }
                        .foregroundStyle(theme.text)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .overlay {
            if let error {
                Notice(title: "Couldn't load", icon: "wifi.slash", message: error) { Task { await load() } }
            } else if !loaded {
                ProgressView()
            } else if items.isEmpty {
                Notice(title: "No collections", icon: "square.stack", message: "Collections you make in Komga appear here.")
            }
        }
        .task(id: model.refresh) { await load() }
    }

    private func load() async {
        guard let client = model.client else { return }
        do {
            items = try await client.collections(library: library.id)
            error = nil
            loaded = true
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct CollectionView: View {
    let collection: SeriesCollection
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    @State private var items: [Series] = []
    @State private var error: String?

    var body: some View {
        ScrollView {
            CoverGrid {
                ForEach(items) { series in
                    SeriesLink(series: series) { SeriesCard(series: series) }.buttonStyle(.plain)
                }
            }
        }
        .overlay { if let error { Notice(title: "Couldn't load", icon: "wifi.slash", message: error) } }
        .background { Backdrop() }
        .navigationTitle(collection.name)
        .toolbar { ToolbarItem(placement: .primaryAction) { SelectButton(items: items.map(Pick.series)) } }
        .task(id: model.refresh) {
            guard let client = model.client else { return }
            do {
                items = try await client.seriesInCollection(collection.id)
                error = nil
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct SeriesView: View {
    let series: Series
    @EnvironmentObject private var shelves: Shelves
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    @State private var books: [Book] = []
    @State private var error: String?

    /// Where to pick up: the book in progress, else the first unread one.
    private var next: Book? {
        let readable = books.filter(\.isReadable)
        return readable.first { $0.readProgress?.completed == false }
            ?? readable.first { $0.readProgress == nil }
            ?? readable.first
    }

    var body: some View {
        ScrollView {
            header
            CoverGrid { ForEach(books) { BookCard(book: $0) } }
        }
        .overlay {
            if books.isEmpty {
                if let error {
                    Notice(title: "Couldn't load", icon: "wifi.slash", message: error) { Task { await load() } }
                } else {
                    ProgressView()
                }
            }
        }
        .background { Backdrop() }
        .navigationTitle(series.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { SelectButton(items: books.map(Pick.book)) }
            ToolbarItem(placement: .primaryAction) {
                Button { shelves.toggleListed(.series(series)) } label: {
                    Label("Reading List", systemImage: shelves.isListed(.series(series)) ? "bookmark.fill" : "bookmark")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { shelves.toggleFavorite(.series(series)) } label: {
                    Label("Favorite", systemImage: shelves.isFavorite(.series(series)) ? "heart.fill" : "heart")
                }
            }
        }
        .task(id: model.refresh) { await load() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(series.title).font(.largeTitle.bold()).foregroundStyle(theme.text)
            if let publisher = series.metadata.publisher, !publisher.isEmpty {
                Text(publisher).foregroundStyle(theme.secondary)
            }
            if let summary = series.metadata.summary, !summary.isEmpty {
                Text(summary).foregroundStyle(theme.text).frame(maxWidth: 700, alignment: .leading)
            }
            if let next {
                HStack(spacing: 12) {
                    Button { model.openBook = next } label: {
                        Label(next.readProgress?.completed == false ? "Continue \(next.title)" : "Read \(next.title)",
                              systemImage: "book")
                            .lineLimit(1)
                    }
                    .buttonStyle(.borderedProminent)
                    Button { books.filter { $0.readProgress?.completed != true }.forEach(model.download) } label: {
                        Label("Download unread", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding([.horizontal, .top], 20)
    }

    private func load() async {
        guard let client = model.client else { return }
        do {
            books = try await client.allBooks(series: series.id)
            error = nil
            SavedChoices.setKomgaDirection(series.metadata.readingDirection, series: series.id)
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}
