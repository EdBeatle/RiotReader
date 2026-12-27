import SwiftUI
import UniformTypeIdentifiers

/// The torrents in your TorBox account.
struct TorrentsView: View {
    enum Show: String, CaseIterable { case all = "All", mine = "Added here" }

    @EnvironmentObject private var torbox: TorBoxModel
    @Environment(\.theme) private var theme
    @Environment(\.scenePhase) private var phase
    @State private var show = Show.all

    private var shown: [TorBoxTorrent] { show == .all ? torbox.torrents : torbox.torrents.filter(torbox.isMine) }

    var body: some View {
        List {
            if torbox.isConnected {
                Section {
                    Picker("Show", selection: $show) { ForEach(Show.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented)
                    if let problem = torbox.problem {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(theme.text)
                    }
                } footer: {
                    if let updated = torbox.updated { Text("Updated at \(updated.formatted(date: .omitted, time: .standard))") }
                }
                .listRowBackground(theme.surface)
                if torbox.isLoaded, !torbox.unlisted.isEmpty {
                    Section {
                        ForEach(torbox.unlisted) { record in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(record.name).foregroundStyle(theme.text).lineLimit(2)
                                Text(record.queuedID != nil && record.torrentID == nil ? "Waiting in TorBox's queue" : "Not in your account anymore")
                                    .font(.subheadline).foregroundStyle(theme.secondary)
                            }
                            .swipeActions { Button("Forget", role: .destructive) { torbox.forget(record) } }
                        }
                    } header: {
                        Text("Sent from here, not listed")
                    }
                    .listRowBackground(theme.surface)
                }
                Section {
                    ForEach(shown) { torrent in
                        NavigationLink(value: Place.torrent(torrent.id)) { TorrentRow(torrent: torrent) }
                    }
                }
                .listRowBackground(theme.surface)
            } else {
                TorBoxKeySection()
            }
        }
        .scrollContentBackground(.hidden)
        .overlay {
            if torbox.isConnected, shown.isEmpty {
                if !torbox.isLoaded, torbox.problem == nil {
                    ProgressView()
                } else if torbox.isLoaded {
                    Notice(title: "No torrents", icon: "tray", message: "Tap + to add a magnet link or a torrent file.")
                }
            }
        }
        .navigationTitle("Torrents")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { torbox.startImport() } label: { Label("Add torrent", systemImage: "plus") }
            }
        }
        .refreshable { await torbox.refresh() }
        .task(id: "\(torbox.isConnected) \(phase == .active)") {
            guard torbox.isConnected, phase == .active else { return }
            // Asks again while something is still downloading.
            while !Task.isCancelled {
                await torbox.refresh()
                repeat { try? await Task.sleep(nanoseconds: 30_000_000_000) } while !Task.isCancelled && !torbox.torrents.contains(where: \.isActive)
            }
        }
    }
}

struct TorrentRow: View {
    let torrent: TorBoxTorrent
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(torrent.title).foregroundStyle(theme.text).lineLimit(2)
            ProgressView(value: torrent.fraction).tint(theme.progress).accessibilityHidden(true)
            Text(torrent.summary).font(.subheadline.monospacedDigit()).foregroundStyle(theme.secondary).lineLimit(2)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

extension TorBoxTorrent {
    var percent: String { fraction.formatted(.percent.precision(.fractionLength(0))) }

    var sizeText: String {
        guard let size, size > 0 else { return "Size unknown" }
        let all = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        if isReady { return all }
        return "\(ByteCountFormatter.string(fromByteCount: Int64(Double(size) * fraction), countStyle: .file)) of \(all)"
    }

    var speedText: String? {
        guard !isReady, let speed = downloadSpeed, speed >= 1, speed < 1e12 else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file) + "/s"
    }

    var summary: String { [status, isReady ? nil : percent, sizeText, speedText].compactMap { $0 }.joined(separator: " · ") }
}

struct TorrentDetailView: View {
    let id: Int
    @EnvironmentObject private var torbox: TorBoxModel
    @Environment(\.theme) private var theme
    @State private var torrent: TorBoxTorrent?
    @State private var problem: String?

    private var shown: TorBoxTorrent? { torrent ?? torbox.torrents.first { $0.id == id } }

    var body: some View {
        List {
            if let torrent = shown {
                Section {
                    Text(torrent.title).font(.headline).foregroundStyle(theme.text).textSelection(.enabled)
                    ProgressView(value: torrent.fraction).tint(theme.progress).accessibilityLabel("Progress").accessibilityValue(torrent.percent)
                    line("Status", torrent.status)
                    line("Progress", torrent.percent)
                    line("Size", torrent.sizeText)
                    if let speed = torrent.speedText { line("Speed", speed) }
                    if let time = time(torrent) { line("Time left", time) }
                    if !torrent.isReady, let seeds = torrent.seeds { line("Seeds and peers", "\(seeds) and \(torrent.peers ?? 0)") }
                    if let date = date(torrent.createdAt) { line("Added", date) }
                    if let date = date(torrent.expiresAt) { line("Kept until", date) }
                } footer: {
                    if torrent.isReady { Text("Comics in it can be opened from Cloud when TorBox is connected there. They can take up to 15 minutes to appear.") }
                }
                .listRowBackground(theme.surface)
                if let files = torrent.files, !files.isEmpty {
                    Section {
                        ForEach(Array(files.enumerated()), id: \.offset) { _, file in
                            line(TorrentText.clean(file.shortName ?? file.name ?? "File"),
                                 file.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "")
                        }
                    } header: {
                        Text(files.count == 1 ? "1 file" : "\(files.count) files")
                    }
                    .listRowBackground(theme.surface)
                }
            }
            if let problem {
                Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(theme.text) }.listRowBackground(theme.surface)
            }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("Torrent")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { Task { await load() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            }
        }
        .refreshable { await load() }
        .task {
            await load()
            while !Task.isCancelled, shown?.isActive == true {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if !Task.isCancelled { await load() }
            }
        }
    }

    private func load() async {
        do {
            torrent = try await torbox.details(id)
            problem = nil
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }

    private func line(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(theme.text)
            Spacer()
            Text(value).foregroundStyle(theme.secondary).multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func time(_ torrent: TorBoxTorrent) -> String? {
        guard torrent.isActive, let eta = torrent.eta, eta > 0, eta < 8_000_000 else { return nil }
        return Duration.seconds(Int(eta)).formatted(.units(allowed: [.days, .hours, .minutes, .seconds], maximumUnitCount: 2))
    }

    private func date(_ text: String?) -> String? {
        guard let text else { return nil }
        let day = Day(iso: String(text.prefix(10)))
        return day?.date.formatted(date: .long, time: .omitted)
    }
}

// MARK: The key

/// Connects, tests and disconnects the TorBox API. Used in Settings and
/// wherever a key turns out to be missing.
struct TorBoxKeySection: View {
    @EnvironmentObject private var torbox: TorBoxModel
    @Environment(\.theme) private var theme
    @State private var key = ""
    @State private var working = false
    @State private var error: String?
    @State private var works = false
    @State private var removing = false

    var body: some View {
        Section {
            if torbox.isConnected {
                Button(working ? "Testing…" : "Test connection") { run { try await torbox.test() } }.disabled(working)
                if works { Label("The API key works", systemImage: "checkmark.circle").foregroundStyle(theme.text) }
                NavigationLink(value: Place.torrents) { Label("Torrents", systemImage: "arrow.down.circle") }
                Button("Remove the API key", role: .destructive) { removing = true }
            } else {
                SecureField("API key", text: $key)
                Button(working ? "Connecting…" : "Connect") { run { try await torbox.connect(key: key) } }.disabled(working || key.isEmpty)
                if let saved = torbox.cloudKey {
                    Button("Use the key from Cloud") { run { try await torbox.connect(key: saved) } }.disabled(working)
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        } header: {
            Text("TorBox torrents")
        } footer: {
            Text("Lets the app add torrents to your TorBox account and show how they're doing. Copy the API key from Settings on torbox.app. It's kept in the Keychain.")
        }
        .confirmationDialog("Remove the TorBox API key?", isPresented: $removing, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { torbox.disconnect(); works = false }
        } message: {
            Text("Your torrents stay in TorBox, and reading comics from Cloud isn't affected.")
        }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        working = true
        works = false
        error = nil
        Task {
            do {
                try await action()
                works = true
                key = ""
            } catch {
                self.error = error.localizedDescription
            }
            working = false
        }
    }
}

// MARK: Adding

/// Shows the import sheet, from the library or on top of an open comic.
struct TorrentImportHost: ViewModifier {
    let isActive: Bool
    @EnvironmentObject private var torbox: TorBoxModel

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { isActive && torbox.importing != nil },
                                           set: { if !$0, isActive { torbox.importing = nil } })) { TorrentImportSheet() }
    }
}

struct TorrentImportSheet: View {
    @EnvironmentObject private var torbox: TorBoxModel
    @Environment(\.theme) private var theme
    @State private var text = ""
    @State private var picking = false
    @State private var confirming = false

    private var item: TorBoxModel.Import? { torbox.importing }

    var body: some View {
        NavigationStack {
            Form {
                if let item {
                    if item.phase == .asking || item.isFailedWithoutTorrent { entry }
                    if let torrent = item.torrent { about(torrent) }
                    result(item)
                    if !torbox.isConnected, item.torrent != nil { TorBoxKeySection() }
                }
            }
            .navigationTitle("Add to TorBox")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(item?.isOver == true ? "Done" : "Cancel") { torbox.importing = nil }.disabled(item?.phase == .sending)
                }
            }
            .interactiveDismissDisabled(item?.phase == .sending)
            .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(filenameExtension: "torrent") ?? .data, .data]) { answer in
                if case .success(let url) = answer { torbox.open(url) }
            }
        }
    }

    private var entry: some View {
        Section {
            TextField("Magnet or link to a torrent file", text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .onSubmit { torbox.load(text: text) }
            PasteButton(payloadType: String.self) { found in
                guard let first = found.first else { return }
                Task { @MainActor in torbox.load(text: first) }
            }
            Button("Continue") { torbox.load(text: text) }.disabled(text.isEmpty)
            Button { picking = true } label: { Label("Choose a torrent file", systemImage: "doc") }
        } footer: {
            Text("You can also share a magnet link or a torrent file from another app to LiveContainer, and pick Riot Reader there.")
        }
    }

    private func about(_ torrent: TorrentImport) -> some View {
        Section {
            Text(torrent.title).font(.headline)
            if let size = torrent.size { line("Size", ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
            if let hash = torrent.hash {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Info hash")
                    Text(hash).font(.caption.monospaced()).foregroundStyle(theme.secondary).textSelection(.enabled)
                }
            }
            if torrent.trackers > 0 { line("Trackers", "\(torrent.trackers)") }
            if torrent.isPrivate { Label("This is a private torrent. Sending it to TorBox may break its site's rules.", systemImage: "lock") }
            if !torrent.files.isEmpty {
                DisclosureGroup(torrent.files.count == 1 ? "1 file" : "\(torrent.files.count) files") {
                    ForEach(Array(torrent.files.prefix(200).enumerated()), id: \.offset) { _, file in
                        line(file.path, ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)).font(.subheadline)
                    }
                    if torrent.files.count > 200 { Text("And \(torrent.files.count - 200) more").font(.subheadline) }
                }
            }
        }
    }

    @ViewBuilder private func result(_ item: TorBoxModel.Import) -> some View {
        Section {
            switch item.phase {
            case .asking: EmptyView()
            case .reading: waiting("Reading the torrent…")
            case .ready: addButton("Add to TorBox")
            case .sending: waiting("Adding it to TorBox…")
            case .added: Label("Added to TorBox", systemImage: "checkmark.circle.fill")
            case .exists(let found):
                Label("Already in your TorBox account", systemImage: "checkmark.circle")
                Text(found.summary).font(.subheadline).foregroundStyle(theme.secondary)
            case .unknown:
                Label("The connection was lost, so it isn't clear whether this was added. Trying again checks your account first.", systemImage: "wifi.exclamationmark")
                addButton("Check and try again")
            case .failed(let reason):
                Label(reason, systemImage: "exclamationmark.triangle")
                if item.torrent != nil { addButton("Try again") }
            }
        }
        // On the section, so the question stays with the button that asked it.
        .confirmationDialog("Add this torrent to TorBox?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Add to TorBox") { torbox.send() }
        } message: {
            Text(item.torrent?.title ?? "")
        }
    }

    private func addButton(_ title: String) -> some View {
        Button(title) { confirming = true }.disabled(!torbox.isConnected)
    }

    private func waiting(_ text: String) -> some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(text)
        }
    }

    private func line(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(theme.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

extension TorBoxModel.Import {
    var isFailedWithoutTorrent: Bool { if case .failed = phase { return torrent == nil } else { return false } }
    var isOver: Bool {
        switch phase {
        case .added, .exists: return true
        default: return false
        }
    }
}
