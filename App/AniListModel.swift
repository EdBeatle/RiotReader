import SwiftUI

struct AniListLogin: Codable {
    var clientID: String
    var token: String?
}

/// Keeps AniList and the comics you read here in step.
@MainActor
final class AniListModel: ObservableObject {
    struct Request: Identifiable {
        let name: String
        var id: String { name }
    }

    @Published private(set) var data: AniListFile { didSet { if data != oldValue { index = data.index() } } }
    @Published private(set) var isSignedIn = false
    @Published private(set) var isLoading = false
    @Published private(set) var problem: String?
    /// Every series on Komga, to find the ones that are on your list.
    @Published private(set) var komga: [Series] = []
    /// A series to link by hand, which opens the sheet for it.
    @Published var linking: Request?

    private let app: AppModel
    private let file: URL
    private var client: AniListClient?
    private var index: [String: Int] = [:]
    private var loaded = Date.distantPast
    private var pushing = false

    init(app: AppModel) {
        self.app = app
        file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("anilist.json")
        let saved = AniListFile.load(file)
        data = saved
        index = saved.index()
        if let token = Logins.anilist.load()?.token {
            client = AniListClient(token: token)
            isSignedIn = true
        }
        app.onFinished = { [weak self] books in self?.finished(books) }
        app.onVolumeRead = { [weak self] series, volume in self?.finished(series, AniReading(volume: volume)) }
    }

    private func change(_ edit: (inout AniListFile) -> Void) {
        var copy = data
        edit(&copy)
        guard copy != data else { return }
        data = copy
        copy.save(file)
    }

    // MARK: Signing in

    var clientID: String { Logins.anilist.load()?.clientID ?? "" }

    func remember(clientID: String) {
        var login = Logins.anilist.load() ?? AniListLogin(clientID: clientID)
        login.clientID = clientID
        Logins.anilist.save(login)
    }

    func signIn(pasted: String) async throws {
        let token = AniListClient.token(in: pasted)
        let client = AniListClient(token: token)
        let user = try await client.viewer()
        Logins.anilist.save(AniListLogin(clientID: clientID, token: token))
        // Someone else's list must not get this one's progress.
        change { if $0.user?.id != user.id { $0 = AniListFile(user: user, links: $0.links, unlinked: $0.unlinked) } }
        self.client = client
        isSignedIn = true
        await refresh(force: true)
    }

    func signOut() {
        Logins.anilist.save(AniListLogin(clientID: clientID))
        client = nil
        isSignedIn = false
        problem = nil
        change { $0 = AniListFile(links: $0.links, unlinked: $0.unlinked) }
    }

    // MARK: The list

    func media(_ status: AniStatus) -> [AniMedia] { data.list.filter { $0.mediaListEntry?.status == status } }

    func refresh(force: Bool = false) async {
        guard let client, let user = data.user, !isLoading, force || Date().timeIntervalSince(loaded) > 300 else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let list = try await client.list(user: user.id)
            change { data in
                data.list = list
                let ids = Set(list.map(\.id))
                data.others = data.others.filter { !ids.contains($0.key) }
            }
            loaded = Date()
            problem = nil
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
        await push()
    }

    func loadKomga() async {
        guard let client = app.client, let all = try? await client.allSeries() else { return }
        komga = all
    }

    func search(_ text: String) async throws -> [AniMedia] {
        guard let client else { throw AniListError.signedOut }
        return try await client.search(text)
    }

    /// A change you make yourself, which may also go back.
    func save(_ change: AniChange, to media: AniMedia) async {
        guard let client else { return }
        do {
            var media = media
            media.mediaListEntry = try await client.save(change, media: media.id)
            self.change {
                $0.update(media)
                $0.waiting[media.id] = nil
            }
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    func setAutomatic(_ isOn: Bool) { change { $0.isAutomatic = isOn } }

    // MARK: Matching

    /// The manga on AniList that a series is, if known.
    func match(_ name: String) -> AniMedia? {
        let key = TrackedMatch.key(name)
        if let id = data.links[key] { return data.media(id: id) }
        guard !data.unlinked.contains(key), !TrackedMatch.isEdition(name) else { return nil }
        return index[key].flatMap(data.media(id:))
    }

    func link(_ name: String, to media: AniMedia?) {
        let key = TrackedMatch.key(name)
        change { data in
            data.links[key] = media?.id
            if let media {
                data.unlinked.remove(key)
                if data.media(id: media.id) == nil { data.update(media) }
            } else {
                data.unlinked.insert(key)
            }
        }
    }

    /// The comics here that belong to a manga.
    func localBooks(of media: AniMedia) -> [Book] {
        (app.comics.map(\.book) + app.cloudBooks).filter { match($0.seriesTitle ?? $0.title)?.id == media.id }
    }

    func komgaBooks(of media: AniMedia) async -> [Book] {
        let downloads = app.downloads.map(\.book).filter { match($0.seriesTitle ?? "")?.id == media.id }
        guard let client = app.client else { return downloads }
        if komga.isEmpty { await loadKomga() }
        var found: [Book] = []
        for series in komga where match(series.title)?.id == media.id || match(series.name)?.id == media.id {
            found += (try? await client.allBooks(series: series.id)) ?? []
        }
        return found.isEmpty ? downloads : found
    }

    // MARK: Progress

    private func finished(_ books: [Book]) {
        guard isSignedIn, data.isAutomatic else { return }
        Task { await send(books) }
    }

    private func finished(_ series: String, _ reading: AniReading) {
        guard isSignedIn, data.isAutomatic, !TrackedMatch.isEdition(series), let media = match(series) else { return }
        queue([media.id: reading])
        Task { await push() }
    }

    /// Works out how far these finished books take you, and tells AniList.
    func send(_ books: [Book]) async {
        var furthest: [Int: AniReading] = [:]
        var last: [Int: (book: Book, reading: AniReading)] = [:]
        for book in books {
            guard let media = match(book.seriesTitle ?? book.title) else { continue }
            let reading = AniReading.from(book)
            furthest[media.id] = (furthest[media.id] ?? AniReading()).merged(reading)
            let other = last[media.id]?.reading
            if other == nil || (reading.volume ?? 0, reading.chapter ?? 0) > (other?.volume ?? 0, other?.chapter ?? 0) {
                last[media.id] = (book, reading)
            }
        }
        // Volumes may name their chapters inside. Only the last one matters.
        for (id, item) in last {
            guard let media = data.media(id: id), item.reading.chapter == nil,
                  item.reading.volume == nil || item.reading.volume ?? 0 > media.mediaListEntry?.progressVolumes ?? 0 else { continue }
            furthest[id] = furthest[id]?.merged(AniReading.from(item.book, names: await app.pageNames(item.book)))
        }
        queue(furthest)
        await push()
    }

    private func queue(_ readings: [Int: AniReading]) {
        change { data in
            for (id, reading) in readings where !reading.isEmpty && data.media(id: id)?.change(for: reading) != nil {
                data.waiting[id] = (data.waiting[id] ?? AniReading()).merged(reading)
            }
        }
    }

    /// Sends what is waiting. Whatever fails stays for next time.
    func push() async {
        guard let client, !pushing, !data.waiting.isEmpty else { return }
        pushing = true
        var failed = false
        do {
            let sending = data.waiting
            try await AniListSync.push(sending, using: client) { id, media in
                change { data in
                    if data.waiting[id] == sending[id] { data.waiting[id] = nil }
                    if let media { data.update(media) }
                }
            }
            problem = nil
        } catch {
            failed = true
            if !(error is CancellationError) { problem = error.localizedDescription }
        }
        pushing = false
        // More may have been read in the meantime.
        if !failed { await push() }
    }
}
