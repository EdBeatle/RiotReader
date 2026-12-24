import SwiftUI

enum Place: Hashable {
    case home, search, readingList, favorites, stats, device, settings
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
                Label("On This iPad", systemImage: "ipad").tag(Place.device)
                if model.config != nil {
                    Section("Komga") {
                        ForEach(model.libraries) { library in
                            Label(library.name, systemImage: "books.vertical").tag(Place.library(library))
                        }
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
                    .navigationDestination(for: LocalFolder.self) { LocalFolderView(folder: $0) }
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
        case .device: DeviceView()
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
                if model.config == nil {
                    Notice(title: "Nothing in progress", icon: "book", message: "Open a comic from On This iPad and it will wait for you here.")
                } else if let problem = error ?? model.connectionError {
                    Notice(title: "Not connected", icon: "wifi.slash", message: problem + "\n\nYour local comics and downloads still work.") {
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
        .onChange(of: model.comics) { reading = merged(reading.filter { !$0.isLocal }) }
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

    private var localReading: [Book] {
        model.comics.map(\.book).filter { $0.readProgress?.completed == false }
    }

    /// Komga and local comics together, latest first.
    private func merged(_ books: [Book]) -> [Book] {
        func date(_ book: Book) -> Date { book.readProgress?.lastModified.flatMap(ProgressSync.date(from:)) ?? .distantPast }
        return (books + localReading).sorted { date($0) > date($1) }
    }

    private func load() async {
        reading = merged(reading.filter { !$0.isLocal })
        guard let client = model.client else { return }
        do {
            async let a = client.books(filter: .inProgress, sort: "readProgress.readDate,desc", size: 20)
            async let b = client.onDeck()
            async let c = client.books(sort: "createdDate,desc", size: 20)
            let (one, two, three) = try await (a, b, c)
            reading = merged(one.content)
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
        let local = model.comics.map(\.book).filter { $0.title.localizedCaseInsensitiveContains(query) }
        guard let client = model.client, !query.isEmpty else {
            series = []; books = local; finished = query; error = nil
            return
        }
        do {
            try await Task.sleep(nanoseconds: 300_000_000)      // wait for typing to pause
            async let a = client.series(search: query, size: 30)
            async let b = client.books(search: query, size: 30)
            let (one, two) = try await (a, b)
            series = one.content
            books = local + two.content
            finished = query
            error = nil
        } catch is CancellationError {
        } catch {
            series = []
            books = local
            finished = query
            if local.isEmpty { self.error = error.localizedDescription }
        }
    }
}
