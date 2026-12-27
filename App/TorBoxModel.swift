import SwiftUI

/// The torrents in your TorBox account, and adding new ones.
@MainActor
final class TorBoxModel: ObservableObject {
    /// One torrent on its way to TorBox, from the link to the result.
    struct Import: Identifiable {
        enum Phase: Equatable {
            /// Waiting for a link or a file.
            case asking
            case reading
            /// Checked, and waiting for your go-ahead.
            case ready
            case sending
            case added
            case exists(TorBoxTorrent)
            /// The connection broke and it isn't clear whether it was added.
            case unknown
            case failed(String)
        }

        let id = UUID()
        var phase: Phase
        var torrent: TorrentImport?
    }

    enum KeyProblem: LocalizedError {
        case keychain
        var errorDescription: String? { "The Keychain didn't accept the key, so it wasn't saved. In LiveContainer, check that the app is signed and try again." }
    }

    @Published private(set) var isConnected = false
    @Published private(set) var torrents: [TorBoxTorrent] = []
    @Published private(set) var records: [TorBoxRecord] = []
    @Published private(set) var isLoaded = false
    @Published private(set) var problem: String?
    @Published private(set) var updated: Date?
    @Published var importing: Import?

    private var client: TorBoxClient?
    private let file: URL
    private var work: Task<Void, Never>?

    init() {
        file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("torbox.json")
        records = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([TorBoxRecord].self, from: $0) } ?? []
        if let key = Logins.torBox.load() { use(key) }
    }

    // MARK: The key

    private func use(_ key: String) {
        client = TorBoxClient(key: key)
        isConnected = true
    }

    /// The key already typed in for reading comics from TorBox, if any.
    var cloudKey: String? {
        guard !isConnected, let cloud = Logins.cloud.load(), cloud.address.host == CloudConfig.torBox.host else { return nil }
        return cloud.password
    }

    /// Only saves a key that works.
    func connect(key: String) async throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        try await TorBoxClient(key: key).test()
        guard Logins.torBox.save(key) else { throw KeyProblem.keychain }
        use(key)
        await refresh()
        // An import may have been waiting for this.
        if importing?.phase == .ready { lookForDuplicate() }
    }

    func test() async throws {
        guard let client else { throw TorBoxError.badKey }
        try await client.test()
    }

    func disconnect() {
        Logins.torBox.delete()
        client = nil
        isConnected = false
        torrents = []
        isLoaded = false
        problem = nil
        updated = nil
    }

    // MARK: The list

    func refresh() async {
        guard let client else { return }
        do {
            let list = try await client.torrents()
            guard !Task.isCancelled else { return }
            torrents = list.sorted { ($0.createdAt ?? "", $0.id) > ($1.createdAt ?? "", $1.id) }
            // Once a queued torrent starts, it gets an ID of its own.
            var known = records
            for index in known.indices where known[index].torrentID == nil {
                known[index].torrentID = list.first { $0.has(hash: known[index].hash) }?.id
            }
            keep(known)
            problem = nil
            isLoaded = true
            updated = Date()
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }

    func details(_ id: Int) async throws -> TorBoxTorrent {
        guard let client else { throw TorBoxError.badKey }
        let torrent = try await client.torrent(id)
        if let index = torrents.firstIndex(where: { $0.id == id }) { torrents[index] = torrent }
        return torrent
    }

    func isMine(_ torrent: TorBoxTorrent) -> Bool { records.contains { $0.matches(torrent) } }

    /// Added from here, but not in the list: queued, or removed since.
    var unlisted: [TorBoxRecord] { records.filter { record in !torrents.contains { record.matches($0) } } }

    func forget(_ record: TorBoxRecord) { keep(records.filter { $0.id != record.id }) }

    private func keep(_ list: [TorBoxRecord]) {
        guard list != records else { return }
        records = list
        try? JSONEncoder().encode(list).write(to: file, options: .atomic)
    }

    // MARK: Adding

    func startImport() { importing = Import(phase: .asking) }

    /// Something another app handed over.
    func open(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        load { try TorrentInput.read(url) }
    }

    func load(text: String) { load { try TorrentInput.find(in: text) } }

    private func load(_ find: () throws -> TorrentInput) {
        // Never lose track of one that is being sent.
        guard importing?.phase != .sending else { return }
        work?.cancel()
        var item = importing ?? Import(phase: .reading)
        item.phase = .reading
        item.torrent = nil
        importing = item
        do {
            let input = try find()
            work = Task {
                do {
                    let torrent = try await TorrentImporter.load(input)
                    guard !Task.isCancelled, importing?.id == item.id else { return }
                    importing?.torrent = torrent
                    importing?.phase = .ready
                    lookForDuplicate()
                } catch is CancellationError {
                } catch {
                    if importing?.id == item.id { importing?.phase = .failed(error.localizedDescription) }
                }
            }
        } catch {
            importing?.phase = .failed(error.localizedDescription)
        }
    }

    /// While you look at the details: is it there already, and what's in it?
    /// Neither holds you up, because sending checks again.
    private func lookForDuplicate() {
        guard let client, let item = importing, let torrent = item.torrent else { return }
        work = Task {
            if let found = try? await TorBoxSubmit.existing(torrent, using: client),
               !Task.isCancelled, importing?.id == item.id, importing?.phase == .ready {
                importing?.phase = .exists(found)
                return
            }
            guard torrent.files.isEmpty, let hash = torrent.hash, let more = try? await client.details(hash: hash),
                  !Task.isCancelled, importing?.id == item.id, importing?.torrent?.hash == hash else { return }
            if torrent.name == nil, let name = more.name, !name.isEmpty { importing?.torrent?.name = name }
            if torrent.size == nil, let size = more.size, size > 0 { importing?.torrent?.size = size }
            importing?.torrent?.files = more.files
        }
    }

    func send() {
        guard let client, let item = importing, let torrent = item.torrent, item.phase != .sending else { return }
        work?.cancel()
        importing?.phase = .sending
        // Finishes even if the sheet is closed.
        work = Task {
            let phase: Import.Phase
            do {
                switch try await TorBoxSubmit.run(torrent, using: client) {
                case .added(let record):
                    keep([record] + records.filter { $0.hash == nil || $0.hash != record.hash })
                    phase = .added
                case .exists(let found): phase = .exists(found)
                case .unknown: phase = .unknown
                }
            } catch {
                phase = .failed(error.localizedDescription)
            }
            if importing?.id == item.id { importing?.phase = phase }
            await refresh()
        }
    }
}
