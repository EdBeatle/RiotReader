import SwiftUI

enum Place: Hashable {
    case home, search, readingList, favorites, stats, settings
    case library(Library)
}

enum LibraryMode: String, CaseIterable { case komga = "Komga", local = "Local", cloud = "Cloud", releases = "Releases" }

struct MainView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var cloud: CloudModel
    @EnvironmentObject private var releases: ReleaseModel
    @Environment(\.theme) private var theme
    @Environment(\.horizontalSizeClass) private var width
    @AppStorage("libraryMode") private var mode = LibraryMode.komga
    @State private var place: Place? = .home
    @State private var path = NavigationPath()
    @State private var localPath = NavigationPath()
    @State private var cloudPath = NavigationPath()
    @State private var localSearch = ""

    var body: some View {
        VStack(spacing: 0) {
            topBar
            switch mode {
            case .komga:
                if model.config == nil { SetupView() } else { komga }
            case .local:
                local
            case .cloud:
                CloudView(path: $cloudPath)
            case .releases:
                NavigationStack { ReleasesView().background { Backdrop() } }
            }
        }
        .background { Backdrop() }
        .sheet(isPresented: $releases.isSearching) { ReleaseSearch() }
    }

    private var hasCloud: Bool { cloud.config != nil }

    // MARK: Top bar

    @ViewBuilder private var topBar: some View {
        let showsTools = mode == .local && localPath.isEmpty
        Group {
            if width == .compact {
                VStack(spacing: 4) {
                    modeSwitch
                    if showsTools { HStack { LocalFilters(search: $localSearch); Spacer(); localButtons } }
                }
            } else {
                ZStack {
                    if showsTools { HStack { LocalFilters(search: $localSearch); Spacer(); localButtons } }
                    if mode == .cloud, cloudPath.isEmpty, hasCloud {
                        HStack { Spacer(); shortcut("Settings", "gearshape") { cloudPath.append(Place.settings) } }
                    }
                    modeSwitch.frame(width: 340)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .frame(minHeight: 48)
    }

    private var modeSwitch: some View {
        Picker("Library", selection: $mode) {
            ForEach(LibraryMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    private var localButtons: some View {
        HStack(spacing: 2) {
            AddMenu()
            shortcut("Reading List", "bookmark") { localPath.append(Place.readingList) }
            shortcut("Favorites", "heart") { localPath.append(Place.favorites) }
            shortcut("Stats", "chart.bar") { localPath.append(Place.stats) }
            shortcut("Settings", "gearshape") { localPath.append(Place.settings) }
        }
    }

    private func shortcut(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).labelStyle(.iconOnly).font(.title3).frame(width: 40, height: 44)
        }
    }

    // MARK: Libraries

    private var local: some View {
        NavigationStack(path: $localPath) {
            LocalView(search: localSearch)
                .background { Backdrop() }
                .toolbar(.hidden, for: .navigationBar)
                .modifier(Destinations())
        }
    }

    private var komga: some View {
        NavigationSplitView {
            List(selection: $place) {
                row("Home", "house", .home)
                row("Search", "magnifyingglass", .search)
                row("Reading List", "bookmark", .readingList)
                row("Favorites", "heart", .favorites)
                row("Stats", "chart.bar", .stats)
                Section("Libraries") {
                    ForEach(model.libraries) { row($0.name, "books.vertical", .library($0)) }
                }
                Section { row("Settings", "gearshape", .settings) }
            }
            .scrollContentBackground(.hidden)
            .background(theme.surface)
            .navigationTitle("Riot Reader")
        } detail: {
            NavigationStack(path: $path) {
                PlaceView(place: place ?? .home).modifier(Destinations())
            }
        }
        .onChange(of: place) { path = NavigationPath() }
        .task { if model.libraries.isEmpty { await model.reload() } }
    }

    /// Coloured by hand, because the sidebar ignores the theme's tint.
    private func row(_ title: String, _ icon: String, _ target: Place) -> some View {
        Label(title, systemImage: icon)
            .foregroundStyle(place == target ? theme.accent : theme.text)
            .tag(target)
    }
}

struct PlaceView: View {
    let place: Place

    var body: some View {
        Group {
            switch place {
            case .home: HomeView()
            case .search: SearchView()
            case .readingList: ReadingListView()
            case .favorites: FavoritesView()
            case .stats: StatsView()
            case .settings: SettingsView()
            case .library(let library): LibraryView(library: library).id(library.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Backdrop() }
    }
}

/// Every screen that can be opened from a list, for both libraries.
struct Destinations: ViewModifier {
    func body(content: Content) -> some View {
        content
            .navigationDestination(for: Place.self) { PlaceView(place: $0) }
            .navigationDestination(for: Series.self) { SeriesView(series: $0) }
            .navigationDestination(for: SeriesCollection.self) { CollectionView(collection: $0) }
            .navigationDestination(for: FolderNode.self) { FolderView(folder: $0) }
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
                    Notice(title: "Not connected", icon: "wifi.slash", message: problem + "\n\nLocal comics and downloads still work: switch to Local at the top.") {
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
