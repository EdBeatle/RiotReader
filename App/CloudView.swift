import SwiftUI

struct CloudView: View {
    @Binding var path: NavigationPath
    @EnvironmentObject private var cloud: CloudModel

    var body: some View {
        if let config = cloud.config {
            NavigationStack(path: $path) {
                CloudFolderView(folder: config.address, title: config.name, isTop: true)
                    .navigationDestination(for: CloudItem.self) { CloudFolderView(folder: $0.url, title: $0.name) }
                    .modifier(Destinations())
            }
            .alert("Cloud", isPresented: Binding(get: { cloud.message != nil }, set: { if !$0 { cloud.message = nil } })) {
                Button("OK") {}
            } message: {
                Text(cloud.message ?? "")
            }
        } else {
            // In a stack too, so Discovery opens without a connected service.
            NavigationStack(path: $path) {
                CloudSetupView().toolbar(.hidden, for: .navigationBar).modifier(Destinations())
            }
        }
    }
}

struct CloudFolderView: View {
    let folder: URL
    let title: String
    var isTop = false

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var cloud: CloudModel
    @Environment(\.theme) private var theme
    @State private var items: [CloudItem] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var search = ""
    @State private var signingOut = false

    private var visible: [CloudItem] {
        items.filter { ($0.isFolder || $0.isComic) && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) }
    }
    private var comics: [CloudItem] { visible.filter(\.isComic) }
    private var missing: [CloudItem] { comics.filter { !cloud.isOnIPad($0) && cloud.downloads[$0.url] == nil } }
    private var reading: [Book] { model.cloudBooks.filter { $0.readProgress?.completed == false } }

    var body: some View {
        List {
            if isTop, search.isEmpty, !reading.isEmpty {
                Section("Continue reading") {
                    ForEach(reading) { book in
                        Button { model.openBook = book } label: {
                            ComicRow(cover: .book(id: book.id, version: book.lastModified), title: book.title,
                                     detail: "Page \(book.readProgress?.page ?? 1) of \(book.media.pagesCount)")
                        }
                        .listRowBackground(theme.surface)
                    }
                }
            }
            Section {
                ForEach(visible) { item in
                    Group {
                        if item.isFolder {
                            NavigationLink(value: item) {
                                Label { Text(item.name).foregroundStyle(theme.text) } icon: {
                                    Image(systemName: "folder.fill").foregroundStyle(theme.accent)
                                }
                            }
                        } else {
                            CloudComicRow(item: item, folder: title)
                        }
                    }
                    .listRowBackground(theme.surface)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background { Backdrop() }
        .overlay {
            if visible.isEmpty {
                if let error {
                    Notice(title: "Couldn't load", icon: "icloud.slash", message: error) { Task { await load() } }
                } else if !loaded {
                    ProgressView()
                } else if !search.isEmpty {
                    Notice(title: "No results for “\(search)”", icon: "magnifyingglass")
                } else {
                    Notice(title: "No comics here", icon: "folder",
                           message: "Only folders and comic files are shown. New files in TorBox can take up to 15 minutes to appear.")
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "Search this folder")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { missing.forEach { cloud.download($0) } } label: {
                        Label("Download all (\(missing.count))", systemImage: "arrow.down.circle")
                    }
                    .disabled(missing.isEmpty)
                    Button { Task { await load() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    if isTop {
                        Button(role: .destructive) { signingOut = true } label: {
                            Label("Sign out of \(title)", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
        .confirmationDialog("Sign out of \(title)?", isPresented: $signingOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { cloud.signOut() }
        } message: {
            Text("Comics you downloaded stay in your Local library.")
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        do {
            items = try await cloud.list(folder)
            error = nil
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
        loaded = true
    }
}

struct CloudComicRow: View {
    let item: CloudItem
    let folder: String
    @EnvironmentObject private var cloud: CloudModel
    @Environment(\.theme) private var theme

    var body: some View {
        let download = cloud.downloads[item.url]
        HStack(spacing: 14) {
            Button { Task { await cloud.open(item) } } label: {
                HStack(spacing: 14) {
                    Image(systemName: "book.closed.fill").foregroundStyle(theme.secondary).frame(width: 26)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(ComicName(file: (item.name as NSString).deletingPathExtension, folder: folder).title)
                            .foregroundStyle(theme.text)
                            .lineLimit(2)
                        Text(detail(download)).font(.subheadline).foregroundStyle(theme.secondary).lineLimit(2)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            trailing(download)
        }
    }

    @ViewBuilder private func trailing(_ download: CloudModel.Download?) -> some View {
        if cloud.opening == item.url {
            ProgressView()
        } else if let download {
            if download.problem == nil {
                ProgressView(value: download.fraction).frame(width: 90)
            } else {
                Button { cloud.download(item, thenOpen: download.opensWhenDone) } label: {
                    Label("Continue download", systemImage: "arrow.clockwise.circle").labelStyle(.iconOnly).font(.title3)
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.accent)
            }
            Button { cloud.cancel(item) } label: {
                Label("Cancel download", systemImage: "xmark.circle.fill").labelStyle(.iconOnly).font(.title3)
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.secondary)
        } else if cloud.isOnIPad(item) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.accent).accessibilityLabel("On this iPad")
        } else {
            Button { cloud.download(item) } label: {
                Label("Download", systemImage: "arrow.down.circle").labelStyle(.iconOnly).font(.title3).frame(width: 40, height: 40)
            }
            .buttonStyle(.plain)
            .foregroundStyle(theme.accent)
        }
    }

    private func detail(_ download: CloudModel.Download?) -> String {
        let size = ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)
        if let download {
            if let problem = download.problem { return problem }
            let done = ByteCountFormatter.string(fromByteCount: download.done, countStyle: .file)
            let state = download.isRunning ? "\(done) of \(size)" : "Waiting to download"
            return download.opensWhenDone ? state + " · Opens when it's ready" : state
        }
        let kind = "\(item.type.uppercased()) · \(size)"
        if cloud.isOnIPad(item) { return kind + " · On this iPad" }
        return item.isStreamable ? kind + " · Tap to read" : kind + " · Downloads first"
    }
}

struct CloudSetupView: View {
    enum Service: String, CaseIterable { case torBox = "TorBox", other = "Other WebDAV" }

    @EnvironmentObject private var cloud: CloudModel
    @State private var service = Service.torBox
    @State private var key = ""
    @State private var address = ""
    @State private var user = ""
    @State private var password = ""
    @State private var error: String?
    @State private var working = false

    var body: some View {
        Form {
            Section {
                Picker("Service", selection: $service) {
                    ForEach(Service.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                if service == .torBox {
                    SecureField("API key", text: $key)
                } else {
                    TextField("Address", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("User name", text: $user)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password)
                }
            } header: {
                Text("Read comics from the cloud")
            } footer: {
                Text(service == .torBox
                     ? "Copy your API key from Settings on torbox.app. Browsing comics here never changes or deletes anything in your account."
                     : "Riot Reader only reads: it never changes or deletes anything on the server.")
            }
            Section {
                Button(action: connect) {
                    HStack {
                        Text(working ? "Connecting…" : "Connect")
                        Spacer()
                        if working { ProgressView() }
                    }
                }
                .disabled(working || (service == .torBox ? key.isEmpty : address.isEmpty))
                if let error { Text(error).foregroundStyle(.red) }
            }
        }
        .scrollContentBackground(.hidden)
        .background { Backdrop() }
    }

    private func connect() {
        let config: CloudConfig
        if service == .torBox {
            config = CloudConfig(name: "TorBox", address: CloudConfig.torBox, user: "torbox",
                                 password: key.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            guard let url = CloudConfig.parse(address) else {
                error = "That address doesn't look right."
                return
            }
            config = CloudConfig(name: url.host ?? "Cloud", address: url, user: user, password: password)
        }
        working = true
        error = nil
        Task {
            do {
                try await cloud.signIn(config)
            } catch {
                self.error = error.localizedDescription
            }
            working = false
        }
    }
}
