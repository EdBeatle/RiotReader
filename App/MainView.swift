import SwiftUI

enum Place: Hashable {
    case home, search, readingList, favorites, stats, downloads, settings
    case library(Library)
}

struct MainView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    @State private var place: Place? = .home
    @State private var path = NavigationPath()

    var body: some View {
        NavigationSplitView {
            List(selection: $place) {
                Label("Home", systemImage: "house").tag(Place.home)
                Label("Search", systemImage: "magnifyingglass").tag(Place.search)
                Label("Reading List", systemImage: "bookmark").tag(Place.readingList)
                Label("Favorites", systemImage: "heart").tag(Place.favorites)
                Label("Stats", systemImage: "chart.bar").tag(Place.stats)
                Label("Downloads", systemImage: "arrow.down.circle").tag(Place.downloads)
                Section("Libraries") {
                    ForEach(model.libraries) { library in
                        Label(library.name, systemImage: "books.vertical").tag(Place.library(library))
                    }
                }
                Section {
                    Label("Settings", systemImage: "gearshape").tag(Place.settings)
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.surface)
            .navigationTitle("Riot Reader")
        } detail: {
            NavigationStack(path: $path) {
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background { Backdrop() }
                    .navigationDestination(for: Series.self) { SeriesView(series: $0) }
                    .navigationDestination(for: SeriesCollection.self) { CollectionView(collection: $0) }
                    .navigationDestination(for: FolderNode.self) { FolderView(folder: $0) }
            }
        }
        .onChange(of: place) { path = NavigationPath() }
        .task { if model.libraries.isEmpty { await model.reload() } }
    }

    @ViewBuilder private var detail: some View {
        switch place ?? .home {
        case .home: HomeView()
        case .search: SearchView()
        case .readingList: ReadingListView()
        case .favorites: FavoritesView()
        case .stats: StatsView()
        case .downloads: DownloadsView()
        case .settings: SettingsView()
        case .library(let library): LibraryView(library: library).id(library.id)
        }
    }
}

struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    @State private var reading: [Book] = []
    @State private var onDeck: [Book] = []
    @State private var latest: [Book] = []
    @State private var loaded = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                shelf("Continue reading", reading)
                shelf("Up next", onDeck)
                shelf("Recently added", latest)
            }
            .padding(.vertical, 20)
        }
        .overlay {
            if reading.isEmpty && onDeck.isEmpty && latest.isEmpty {
                if let problem = error ?? model.connectionError {
                    Notice(title: "Not connected", icon: "wifi.slash", message: problem + "\n\nYour downloads still work.") {
                        Task { await model.reload() }
                    }
                } else if loaded {
                    Notice(title: "Nothing here yet", icon: "books.vertical", message: "Add comics to Komga and they'll show up.")
                } else {
                    ProgressView()
                }
            }
        }
        .navigationTitle("Home")
        .refreshable { await model.reload() }
        .task(id: model.refresh) { await load() }
    }

    @ViewBuilder private func shelf(_ title: String, _ books: [Book]) -> some View {
        if !books.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.title2.bold()).foregroundStyle(theme.text).padding(.horizontal, 20)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(books) { BookCard(book: $0, showsSeries: true).frame(width: 150) }
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
    }

    private func load() async {
        guard let client = model.client else { return }
        do {
            async let a = client.books(filter: .inProgress, sort: "readProgress.readDate,desc", size: 20)
            async let b = client.onDeck()
            async let c = client.books(sort: "createdDate,desc", size: 20)
            let (one, two, three) = try await (a, b, c)
            reading = one.content
            onDeck = two
            latest = three.content
            error = nil
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
        loaded = true
    }
}

struct SearchView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    @State private var text = ""
    @State private var series: [Series] = []
    @State private var books: [Book] = []
    @State private var finished = ""
    @State private var error: String?

    var body: some View {
        ScrollView {
            if !series.isEmpty {
                heading("Series")
                CoverGrid { ForEach(series) { item in NavigationLink(value: item) { SeriesCard(series: item) }.buttonStyle(.plain) } }
            }
            if !books.isEmpty {
                heading("Books")
                CoverGrid { ForEach(books) { BookCard(book: $0, showsSeries: true) } }
            }
        }
        .overlay {
            if let error {
                Notice(title: "Search failed", icon: "wifi.slash", message: error)
            } else if series.isEmpty && books.isEmpty {
                if finished.isEmpty {
                    Notice(title: "Search your comics", icon: "magnifyingglass")
                } else {
                    Notice(title: "No results for “\(finished)”", icon: "magnifyingglass")
                }
            }
        }
        .navigationTitle("Search")
        .searchable(text: $text, prompt: "Series or book")
        .autocorrectionDisabled()
        .task(id: text) { await search() }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.title2.bold()).foregroundStyle(theme.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.top, 16)
    }

    private func search() async {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard let client = model.client, !query.isEmpty else {
            series = []; books = []; finished = ""; error = nil
            return
        }
        do {
            try await Task.sleep(nanoseconds: 300_000_000)      // wait for typing to pause
            async let a = client.series(search: query, size: 30)
            async let b = client.books(search: query, size: 30)
            let (one, two) = try await (a, b)
            series = one.content
            books = two.content
            finished = query
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct DownloadsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            if let error = model.downloadError {
                Label(error, systemImage: "exclamationmark.triangle").padding(20)
            }
            CoverGrid { ForEach(model.downloads) { BookCard(book: $0.book, showsSeries: true) } }
        }
        .overlay {
            if model.downloads.isEmpty {
                Notice(title: "No downloads", icon: "arrow.down.circle",
                       message: "Touch and hold a book, then choose Download to read it without a connection.")
            }
        }
        .navigationTitle("Downloads")
        .task(id: model.refresh) { await model.reloadDownloads() }
    }
}
