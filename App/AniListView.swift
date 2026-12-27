import AuthenticationServices
import SwiftUI
import UIKit

/// Your AniList, starting with Plan to Read.
struct AniListView: View {
    @EnvironmentObject private var anilist: AniListModel
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    @AppStorage("aniListStatus") private var status = AniStatus.planning
    @State private var connecting = false
    @State private var searching = false
    @State private var text = ""

    private var shown: [AniMedia] {
        let list = anilist.media(status)
        return text.isEmpty ? list : list.filter { media in
            [media.title.english, media.title.romaji, media.name].contains { $0?.localizedCaseInsensitiveContains(text) == true }
        }
    }

    var body: some View {
        let here = self.here
        List {
            if anilist.isSignedIn {
                Section {
                    Picker("List", selection: $status) {
                        ForEach(AniStatus.allCases, id: \.self) { Text("\($0.label) (\(anilist.media($0).count))").tag($0) }
                    }
                    if !anilist.data.waiting.isEmpty {
                        Label("\(anilist.data.waiting.count) waiting to be sent", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(theme.secondary)
                    }
                    if let problem = anilist.problem {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(theme.text)
                    }
                }
                .listRowBackground(theme.surface)
                Section {
                    ForEach(shown) { media in
                        NavigationLink(value: Place.aniListTitle(media.id)) { AniRow(media: media, isHere: here.contains(media.id)) }
                    }
                }
                .listRowBackground(theme.surface)
            }
        }
        .scrollContentBackground(.hidden)
        .overlay { empty }
        .refreshable {
            await anilist.refresh(force: true)
            await anilist.loadKomga()
        }
        .navigationTitle("AniList")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { searching = true } label: { Label("Search AniList", systemImage: "magnifyingglass") }.disabled(!anilist.isSignedIn)
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if anilist.isSignedIn {
                        if let user = anilist.data.user { Text("Signed in as \(user.name)") }
                        Toggle("Update AniList when I finish something", isOn: Binding(get: { anilist.data.isAutomatic }, set: { anilist.setAutomatic($0) }))
                        Button(role: .destructive) { anilist.signOut() } label: { Label("Sign out", systemImage: "xmark") }
                    } else {
                        Button { connecting = true } label: { Label("Sign in", systemImage: "link") }
                    }
                } label: {
                    Label("Options", systemImage: "ellipsis.circle")
                }
            }
        }
        .searchable(text: $text, prompt: "Filter this list")
        .sheet(isPresented: $connecting) { AniListSheet() }
        .sheet(isPresented: $searching) { AniSearch(linking: nil) }
        .task {
            await anilist.refresh()
            await anilist.loadKomga()
        }
    }

    /// What you have on the iPad, in the cloud or on Komga.
    private var here: Set<Int> {
        let names = Set((model.comics.map(\.book) + model.cloudBooks).map { $0.seriesTitle ?? $0.title }).union(anilist.komga.map(\.title))
        return Set(names.compactMap { anilist.match($0)?.id })
    }

    @ViewBuilder private var empty: some View {
        if !anilist.isSignedIn {
            VStack(spacing: 14) {
                Notice(title: "Connect AniList", icon: "link",
                       message: "See your Plan to Read here, and let the app update your list as you finish volumes and chapters.")
                Button("Sign in") { connecting = true }.buttonStyle(.borderedProminent)
            }
            .fixedSize(horizontal: false, vertical: true)
        } else if anilist.isLoading && anilist.data.list.isEmpty {
            ProgressView()
        }
    }
}

struct AniRow: View {
    let media: AniMedia
    var isHere = false
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 14) {
            ReleaseCover(urls: [media.cover].compactMap { $0 })
            VStack(alignment: .leading, spacing: 3) {
                Text(media.name).foregroundStyle(theme.text).lineLimit(2)
                Text(media.progressLine).font(.subheadline).foregroundStyle(theme.secondary).lineLimit(1)
                if isHere { Label("In your library", systemImage: "books.vertical").font(.caption).foregroundStyle(theme.accent) }
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }
}

extension AniMedia {
    /// "Volume 3 of 14 · Chapter 24 of 120", or how long it is.
    var progressLine: String {
        func part(_ name: String, _ done: Int?, _ all: Int?) -> String? {
            guard let done, done > 0 else { return nil }
            return "\(name) \(done)" + (all.map { " of \($0)" } ?? "")
        }
        let read = [part("Volume", mediaListEntry?.progressVolumes, volumes), part("Chapter", mediaListEntry?.progress, chapters)].compactMap { $0 }
        if !read.isEmpty { return read.joined(separator: " · ") }
        let length = [volumes.map { $0 == 1 ? "1 volume" : "\($0) volumes" }, chapters.map { $0 == 1 ? "1 chapter" : "\($0) chapters" }].compactMap { $0 }
        return length.isEmpty ? (status == "RELEASING" ? "Ongoing" : isNovel ? "Novel" : "Manga") : length.joined(separator: " · ")
    }
}

/// One manga: your progress on AniList, and your copies of it.
struct AniTitleView: View {
    let id: Int
    @EnvironmentObject private var anilist: AniListModel
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var releases: ReleaseModel
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL
    @State private var books: [Book] = []
    @State private var volumes = 0
    @State private var chapters = 0
    @State private var working = false

    private var media: AniMedia? { anilist.data.media(id: id) }

    /// How far the finished books here go.
    private var read: AniReading {
        books.filter { $0.readProgress?.completed == true }.reduce(AniReading()) { $0.merged(AniReading.from($1)) }
    }

    /// Unread books that AniList says you have read.
    private func behind(_ media: AniMedia) -> [Book] {
        let entry = media.mediaListEntry
        return books.filter { book in
            guard book.readProgress?.completed != true else { return false }
            let reading = AniReading.from(book)
            if let volume = reading.volume { return volume <= entry?.progressVolumes ?? 0 }
            if let chapter = reading.chapter { return chapter <= entry?.progress ?? 0 }
            return false
        }
    }

    var body: some View {
        ScrollView {
            if let media {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .top, spacing: 16) {
                        ReleaseCover(urls: [media.cover].compactMap { $0 })
                        VStack(alignment: .leading, spacing: 5) {
                            Text(media.name).font(.title2.bold()).foregroundStyle(theme.text)
                            if media.englishName != media.name { Text(media.englishName).foregroundStyle(theme.secondary) }
                            Text(media.progressLine).foregroundStyle(theme.secondary)
                        }
                    }
                    progress(media)
                    sync(media)
                    official(media)
                    if let problem = anilist.problem { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(theme.text) }
                }
                .padding(20)
                if !books.isEmpty {
                    CoverGrid { ForEach(books) { BookCard(book: $0) } }
                }
            }
        }
        .overlay { if media == nil { Notice(title: "Not on your list", icon: "books.vertical") } }
        .navigationTitle(media?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { SelectButton(items: books.map(Pick.book)) }
            ToolbarItem(placement: .primaryAction) {
                if let media {
                    Menu {
                        Button { releases.find(media.englishName) } label: { Label("Track releases", systemImage: "bell") }
                        if let site = media.siteUrl.flatMap(URL.init(string:)) {
                            Button { openURL(site) } label: { Label("Open on AniList", systemImage: "safari") }
                        }
                    } label: {
                        Label("More", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
        .onChange(of: media?.mediaListEntry, initial: true) { _, entry in
            volumes = entry?.progressVolumes ?? 0
            chapters = entry?.progress ?? 0
        }
        .task(id: "\(model.refresh) \(model.comics.count) \(anilist.data.links.count)") {
            guard let media else { return }
            let local = anilist.localBooks(of: media)
            books = local.sorted(by: ComicGroup.inOrder)
            let komga = await anilist.komgaBooks(of: media)
            if !Task.isCancelled { books = (local + komga).sorted(by: ComicGroup.inOrder) }
        }
    }

    private func progress(_ media: AniMedia) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Status", selection: Binding(get: { media.mediaListEntry?.status ?? .planning },
                                                set: { save(AniChange(status: $0), media) })) {
                ForEach(AniStatus.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Stepper("Volume \(volumes)", value: $volumes, in: 0...(media.volumes ?? 9999))
            Stepper("Chapter \(chapters)", value: $chapters, in: 0...(media.chapters ?? 9999))
            if isEdited(media) {
                Button("Save to AniList") { save(AniChange(volumes: volumes, chapters: chapters), media) }.buttonStyle(.borderedProminent)
            }
        }
        .foregroundStyle(theme.text)
        .padding(16)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 12))
        .disabled(working)
    }

    private func isEdited(_ media: AniMedia) -> Bool {
        let savedVolumes: Int = media.mediaListEntry?.progressVolumes ?? 0
        let savedChapters: Int = media.mediaListEntry?.progress ?? 0
        return volumes != savedVolumes || chapters != savedChapters
    }

    /// Offers to bring the two sides together when one is ahead.
    @ViewBuilder private func sync(_ media: AniMedia) -> some View {
        let missing = behind(media)
        if media.change(for: read) != nil {
            Button {
                working = true
                Task {
                    await anilist.send(books.filter { $0.readProgress?.completed == true })
                    working = false
                }
            } label: {
                Label("Send what I've read here to AniList", systemImage: "arrow.up.circle")
            }
            .buttonStyle(.bordered)
            .disabled(working)
        }
        if !missing.isEmpty {
            Button {
                working = true
                Task {
                    await model.mark(missing, read: true)
                    working = false
                }
            } label: {
                Label(missing.count == 1 ? "Mark 1 comic as read, as on AniList" : "Mark \(missing.count) comics as read, as on AniList", systemImage: "arrow.down.circle")
            }
            .buttonStyle(.bordered)
            .disabled(working)
        }
    }

    @ViewBuilder private func official(_ media: AniMedia) -> some View {
        let links = media.readingLinks
        if !links.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Read officially").font(.headline).foregroundStyle(theme.text)
                ForEach(links, id: \.url) { link in
                    Link(link.title, destination: link.url)
                }
            }
        }
    }

    private func save(_ change: AniChange, _ media: AniMedia) {
        working = true
        Task {
            await anilist.save(change, to: media)
            working = false
        }
    }
}

/// Finds a manga on AniList, to link a series to it or to plan reading it.
struct AniSearch: View {
    /// The series to link; nil to just add to Plan to Read.
    let linking: String?
    @EnvironmentObject private var anilist: AniListModel
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var found: [AniMedia] = []
    @State private var searched = ""
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            List {
                if let linking, let current = anilist.match(linking) {
                    Section {
                        AniRow(media: current)
                        Button("Not this one", role: .destructive) { anilist.link(linking, to: nil) }
                    } header: {
                        Text("Linked to")
                    }
                    .listRowBackground(theme.surface)
                }
                if let problem { Section { Text(problem).foregroundStyle(theme.secondary) }.listRowBackground(theme.surface) }
                Section {
                    ForEach(found) { row($0) }
                }
                .listRowBackground(theme.surface)
            }
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .overlay {
                if found.isEmpty, problem == nil, !searched.isEmpty {
                    Notice(title: "No results for “\(searched)”", icon: "magnifyingglass", message: "Try the Japanese title, or fewer words.")
                }
            }
            .navigationTitle(linking ?? "Search AniList")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $text, prompt: "Manga")
            .autocorrectionDisabled()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear {
            if let linking, text.isEmpty { text = linking.replacingOccurrences(of: #"\s*\(.*?\)"#, with: "", options: .regularExpression) }
        }
        .task(id: text) { await search() }
    }

    @ViewBuilder private func row(_ media: AniMedia) -> some View {
        let known = anilist.data.media(id: media.id) ?? media
        if let linking {
            Button {
                anilist.link(linking, to: media)
                dismiss()
                // Catch up with what was already read.
                Task { await catchUp(media) }
            } label: { AniRow(media: known) }
        } else {
            HStack {
                AniRow(media: known)
                if let status = known.mediaListEntry?.status {
                    Text(status.label).font(.subheadline).foregroundStyle(theme.secondary)
                } else {
                    Button("Plan to Read") { Task { await anilist.save(AniChange(status: .planning), to: media) } }.buttonStyle(.bordered)
                }
            }
        }
    }

    private func catchUp(_ media: AniMedia) async {
        guard anilist.data.isAutomatic else { return }
        let books = await anilist.localBooks(of: media) + anilist.komgaBooks(of: media)
        await anilist.send(books.filter { $0.readProgress?.completed == true })
    }

    private func search() async {
        let query = text.trimmingCharacters(in: .whitespaces)
        guard query.count > 1 else {
            found = []; searched = ""; problem = nil
            return
        }
        do {
            try await Task.sleep(nanoseconds: 600_000_000)      // wait for typing to pause
            let result = try await anilist.search(query)
            guard !Task.isCancelled else { return }
            found = result
            problem = nil
        } catch is CancellationError {
            return
        } catch {
            problem = error.localizedDescription
        }
        searched = query
    }
}

struct AniListSheet: View {
    @EnvironmentObject private var anilist: AniListModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.webAuthenticationSession) private var window
    @State private var clientID = ""
    @State private var token = ""
    @State private var copied = false
    @State private var working = false
    @State private var error: String?

    private var page: URL? { AniListClient.signInPage(clientID: clientID.trimmingCharacters(in: .whitespaces)) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let site = URL(string: "https://anilist.co/settings/developer") { Link("Open AniList's developer page", destination: site) }
                    Button(copied ? "Copied" : "Copy the redirect address") {
                        UIPasteboard.general.string = AniListClient.redirect
                        copied = true
                    }
                    TextField("Client ID", text: $clientID).keyboardType(.numberPad)
                } header: {
                    Text("Once only")
                } footer: {
                    Text("Create a client there, or edit the one you have. Name it Riot Reader and set its Redirect URL to \(AniListClient.redirect). Then type its ID here, which is a short number. The app doesn't need the secret.")
                }
                Section {
                    Button(working ? "Signing in…" : "Sign in", action: signIn).disabled(working || page == nil)
                    if let error { Text(error).foregroundStyle(.red) }
                } footer: {
                    Text("AniList opens in a small window and signs you in for a year.")
                }
                Section {
                    DisclosureGroup("If the window doesn't work") {
                        Text("Change the client's Redirect URL to https://anilist.co/api/v2/oauth/pin. AniList then shows a long token, which you can paste here.")
                            .font(.subheadline)
                        Button("Open the page in the browser") {
                            anilist.remember(clientID: clientID)
                            if let page { openURL(page) }
                        }
                        .disabled(page == nil)
                        SecureField("Token", text: $token)
                        Button("Connect with the token") { connect(token) }.disabled(working || token.isEmpty)
                    }
                }
            }
            .navigationTitle("Connect AniList")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .onAppear { clientID = anilist.clientID }
    }

    private func signIn() {
        guard let page else { return }
        working = true
        error = nil
        Task {
            do {
                let answer = try await window.authenticate(using: page, callbackURLScheme: AniListClient.scheme)
                guard answer.absoluteString.contains("access_token=") else { throw AniListError.server("sign-in was declined") }
                connect(answer.absoluteString)
            } catch {
                working = false
                // Closing the window yourself isn't a problem to report.
                if (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin { self.error = error.localizedDescription }
            }
        }
    }

    private func connect(_ answer: String) {
        working = true
        error = nil
        anilist.remember(clientID: clientID.trimmingCharacters(in: .whitespaces))
        Task {
            do {
                try await anilist.signIn(pasted: answer)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            working = false
        }
    }
}

/// On the card at the end of a book: what AniList knows, or a way to link it.
struct AniListEnd: View {
    let book: Book
    let isManga: Bool
    @EnvironmentObject private var anilist: AniListModel
    @State private var linking = false

    private var name: String { book.seriesTitle ?? book.title }

    var body: some View {
        if anilist.isSignedIn {
            if let media = anilist.match(name) {
                let isWaiting = anilist.data.waiting[media.id] != nil
                Label(isWaiting ? "AniList: waiting to update" : "AniList: \(media.progressLine)",
                      systemImage: isWaiting ? "arrow.triangle.2.circlepath" : "checkmark.circle")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
            } else if isManga {
                Button { linking = true } label: { Label("Link to AniList", systemImage: "link") }
                    .sheet(isPresented: $linking) { AniSearch(linking: name) }
            }
        }
    }
}
