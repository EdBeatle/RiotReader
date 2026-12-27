import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// New entries from the feeds you follow. The same screen wherever it's opened.
struct DiscoveryView: View {
    @EnvironmentObject private var discovery: DiscoveryModel
    @Environment(\.theme) private var theme
    @State private var adding = false
    @State private var marking = false
    /// Long lists grow as you scroll.
    @State private var shown = 200

    var body: some View {
        List {
            Section {
                ForEach(discovery.entries.prefix(shown)) { entry in
                    NavigationLink(value: Place.feedEntry(entry.id)) { EntryRow(entry: entry, feed: discovery.name(of: entry.feed)) }
                        .swipeActions { ReadButton(entry: entry) }
                        .contextMenu { ReadButton(entry: entry) }
                }
                if discovery.entries.count > shown {
                    ProgressView().frame(maxWidth: .infinity).onAppear { shown += 200 }
                }
            } header: {
                if !discovery.feeds.isEmpty, discovery.isLoaded { heading }
            }
            .listRowBackground(theme.surface)
        }
        .scrollContentBackground(.hidden)
        .overlay { empty }
        .navigationTitle("Discovery")
        .searchable(text: $discovery.query.text, prompt: "Search all feeds")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu { filters } label: {
                    Label("Filter and sort", systemImage: isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .disabled(discovery.feeds.isEmpty)
            }
            ToolbarItem(placement: .primaryAction) {
                if discovery.isRefreshing {
                    ProgressView().accessibilityLabel("Refreshing")
                } else {
                    Button { Task { await discovery.refreshAll() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                        .disabled(discovery.feeds.isEmpty)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { adding = true } label: { Label("Add a feed", systemImage: "plus") }
            }
            ToolbarItem(placement: .primaryAction) {
                NavigationLink(value: Place.feeds) { Label("Manage feeds", systemImage: "list.bullet") }
            }
        }
        .refreshable { await discovery.refreshAll() }
        .sheet(isPresented: $adding) { AddFeedSheet() }
        .confirmationDialog("Mark all \(unreadShown.formatted()) unread entries in this list as read?", isPresented: $marking, titleVisibility: .visible) {
            Button("Mark as read") { discovery.mark(discovery.entries, read: true) }
        } message: {
            Text("Only the ones that match your search and filters.")
        }
        .alert("Discovery", isPresented: Binding(get: { discovery.message != nil }, set: { if !$0 { discovery.message = nil } })) {
            Button("OK") {}
        } message: {
            Text(discovery.message ?? "")
        }
        .onChange(of: discovery.query) { shown = 200 }
        .task { discovery.checkDue() }
    }

    @ViewBuilder private var filters: some View {
        Picker("Feed", selection: $discovery.query.feed) {
            Text("All feeds" + count(discovery.unreadTotal)).tag(String?.none)
            ForEach(discovery.feeds) { Text($0.name + count(discovery.unread[$0.id] ?? 0)).tag(String?.some($0.id)) }
        }
        .pickerStyle(.menu)
        Picker("Published", selection: $discovery.query.period) {
            ForEach(FeedQuery.Period.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.menu)
        Picker("Sort", selection: $discovery.query.sort) {
            ForEach(FeedQuery.Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.menu)
        Toggle("Only unread", isOn: $discovery.query.unreadOnly)
        if isFiltered { Button("Clear filters") { clear() } }
        Divider()
        Button { marking = true } label: { Label("Mark all as read", systemImage: "checkmark.circle") }
            .disabled(unreadShown == 0)
    }

    private var isFiltered: Bool { discovery.query.feed != nil || discovery.query.period != .any || discovery.query.unreadOnly }
    private var unreadShown: Int { discovery.entries.reduce(0) { $0 + ($1.isRead ? 0 : 1) } }

    private func clear() {
        discovery.query.feed = nil
        discovery.query.period = .any
        discovery.query.unreadOnly = false
    }

    /// Says what the list is showing, so an active filter is never a mystery.
    private var heading: some View {
        var parts = [discovery.entries.count == 1 ? "1 entry" : "\(discovery.entries.count.formatted()) entries"]
        if let feed = discovery.query.feed { parts.append(discovery.name(of: feed)) }
        if discovery.query.period != .any { parts.append(discovery.query.period.rawValue) }
        if discovery.query.unreadOnly { parts.append("Only unread") }
        return Text(parts.joined(separator: " · "))
    }

    private func count(_ number: Int) -> String { number > 0 ? " (\(number.formatted()))" : "" }

    @ViewBuilder private var empty: some View {
        if !discovery.isLoaded {
            ProgressView()
        } else if discovery.feeds.isEmpty {
            VStack(spacing: 14) {
                Notice(title: "Follow a feed", icon: "newspaper",
                       message: "Add the address of any site with an RSS or Atom feed, such as a publisher's news or a comics blog. Or bring your list from another reader, in Manage feeds.")
                Button("Add a feed") { adding = true }.buttonStyle(.borderedProminent)
            }
            .fixedSize(horizontal: false, vertical: true)
        } else if discovery.entries.isEmpty, !discovery.isRefreshing {
            Notice(title: "Nothing here", icon: "newspaper", message: isFiltered || !discovery.query.text.isEmpty ? "No saved entries match your search and filters." : "These feeds have no entries yet.")
                .allowsHitTesting(false)
        }
    }
}

struct ReadButton: View {
    let entry: FeedEntry
    @EnvironmentObject private var discovery: DiscoveryModel

    var body: some View {
        Button { discovery.mark([entry], read: !entry.isRead) } label: {
            Label(entry.isRead ? "Mark as unread" : "Mark as read", systemImage: entry.isRead ? "circle.fill" : "circle")
        }
    }
}

struct EntryRow: View {
    let entry: FeedEntry
    let feed: String
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Circle().fill(entry.isRead ? Color.clear : theme.badge ?? theme.accent).frame(width: 9, height: 9).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title).fontWeight(entry.isRead ? .regular : .semibold).foregroundStyle(theme.text).lineLimit(2)
                Text("\(feed) · \(entry.day.formatted(.relative(presentation: .named)))").font(.subheadline).foregroundStyle(theme.secondary).lineLimit(1)
            }
            Spacer()
            if entry.torrent != nil {
                Image(systemName: "arrow.down.circle").foregroundStyle(theme.secondary).accessibilityLabel("Has a torrent")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(entry.isRead ? "Read" : "Unread")
    }
}

struct FeedEntryView: View {
    let id: String
    @EnvironmentObject private var discovery: DiscoveryModel
    @EnvironmentObject private var torbox: TorBoxModel
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL
    @State private var entry: FeedEntry?
    @State private var loaded = false

    var body: some View {
        ScrollView {
            if let entry {
                VStack(alignment: .leading, spacing: 16) {
                    Text(entry.title).font(.title2.bold()).foregroundStyle(theme.text).textSelection(.enabled)
                    Text([discovery.name(of: entry.feed), entry.author, entry.day.formatted(date: .long, time: .shortened)]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(theme.secondary)
                    if !entry.summary.isEmpty { Text(entry.summary).foregroundStyle(theme.text).textSelection(.enabled) }
                    HStack(spacing: 12) {
                        if let link = entry.link.flatMap(URL.init(string:)) {
                            Button { openURL(link) } label: { Label("Open in the browser", systemImage: "safari") }.buttonStyle(.bordered)
                        }
                        if let torrent = entry.torrent {
                            // The importer checks it, looks for duplicates and asks first.
                            Button { torbox.load(text: torrent) } label: { Label("Add to TorBox", systemImage: "arrow.down.circle") }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(24)
            }
        }
        .overlay { if loaded, entry == nil { Notice(title: "This entry is gone", icon: "newspaper", message: "Its feed was removed, or it was dropped to make room.") } }
        .navigationTitle(entry.map { discovery.name(of: $0.feed) } ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if let entry {
                    Button {
                        discovery.mark([entry], read: !entry.isRead)
                        self.entry?.isRead.toggle()
                    } label: {
                        Label(entry.isRead ? "Mark as unread" : "Mark as read", systemImage: entry.isRead ? "circle" : "circle.fill")
                    }
                }
            }
        }
        .task {
            guard entry == nil else { return }
            entry = await discovery.entry(id)
            loaded = true
            if let entry, !entry.isRead {
                discovery.mark([entry], read: true)
                self.entry?.isRead = true
            }
        }
    }
}

// MARK: Managing

struct FeedsView: View {
    @EnvironmentObject private var discovery: DiscoveryModel
    @Environment(\.theme) private var theme
    @State private var adding = false
    @State private var picking = false
    @State private var export: URL?
    @State private var renaming: Feed?
    @State private var removing: Feed?
    @State private var name = ""

    private var folders: [String] { Set(discovery.feeds.compactMap(\.folder)).sorted() }

    var body: some View {
        List {
            Section {
                Picker("Look for new entries", selection: $discovery.interval) {
                    ForEach(DiscoveryModel.intervals, id: \.self) { Text(DiscoveryModel.label($0)).tag($0) }
                }
            } footer: {
                Text("Feeds are checked while Riot Reader is open, not in the background. Some ask for longer pauses, and feeds with problems are tried less often. The newest \(FeedBox.limit.formatted()) entries of each feed are kept, using \(ByteCountFormatter.string(fromByteCount: discovery.size, countStyle: .file)).")
            }
            .listRowBackground(theme.surface)
            group(nil)
            ForEach(folders, id: \.self) { group($0) }
            Section {
                Button { picking = true } label: { Label("Import from an OPML file", systemImage: "square.and.arrow.down") }
                if let export {
                    ShareLink(item: export) { Label("Export as an OPML file", systemImage: "square.and.arrow.up") }
                }
            } footer: {
                Text("OPML is how feed readers exchange subscriptions. If a feed's address contains a personal key, the exported file does too.")
            }
            .listRowBackground(theme.surface)
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("Feeds")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { adding = true } label: { Label("Add a feed", systemImage: "plus") }
            }
        }
        .sheet(isPresented: $adding) { AddFeedSheet() }
        .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(filenameExtension: "opml") ?? .data, .xml, .data]) { answer in
            if case .success(let url) = answer { Task { await discovery.importOPML(url) } }
        }
        .alert("Rename feed", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { feed in
            TextField("Name", text: $name)
            Button("Save") { discovery.rename(feed, to: name) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Leave it empty to use the feed's own name.")
        }
        .confirmationDialog("Stop following “\(removing?.name ?? "")”?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { feed in
            Button("Stop following", role: .destructive) { discovery.remove(feed) }
        } message: { _ in
            Text("Its entries are deleted from this iPad.")
        }
        .alert("Feeds", isPresented: Binding(get: { discovery.message != nil }, set: { if !$0 { discovery.message = nil } })) {
            Button("OK") {}
        } message: {
            Text(discovery.message ?? "")
        }
        .task(id: discovery.feeds) {
            export = await discovery.exportOPML()
            await discovery.measure()
        }
    }

    @ViewBuilder private func group(_ folder: String?) -> some View {
        let members = discovery.feeds.filter { $0.folder == folder }
        if !members.isEmpty {
            Section {
                ForEach(members) { feed in
                    row(feed)
                        .swipeActions { Button("Remove", role: .destructive) { removing = feed } }
                        .contextMenu {
                            Button { Task { await discovery.refresh([feed.id]) } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                            Button { name = feed.name; renaming = feed } label: { Label("Rename", systemImage: "pencil") }
                            Button { UIPasteboard.general.string = feed.address.absoluteString } label: { Label("Copy address", systemImage: "doc.on.doc") }
                            Button(role: .destructive) { removing = feed } label: { Label("Remove", systemImage: "trash") }
                        }
                }
            } header: {
                Text(folder ?? (folders.isEmpty ? "Feeds" : "No folder"))
            }
            .listRowBackground(theme.surface)
        }
    }

    private func row(_ feed: Feed) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(feed.name).foregroundStyle(theme.text).lineLimit(1)
                Text(feed.problem ?? detail(feed)).font(.subheadline).foregroundStyle(theme.secondary).lineLimit(2)
            }
            Spacer()
            if feed.problem != nil { Image(systemName: "exclamationmark.triangle").foregroundStyle(theme.secondary).accessibilityLabel("Problem") }
            if let count = discovery.unread[feed.id], count > 0 {
                Text(count.formatted()).font(.subheadline.monospacedDigit()).foregroundStyle(theme.secondary).accessibilityLabel("\(count) unread")
            }
        }
    }

    private func detail(_ feed: Feed) -> String {
        let host = feed.address.host ?? ""
        guard let checked = feed.checked else { return host }
        return "\(host) · Checked \(checked.formatted(.relative(presentation: .named)))"
    }
}

struct AddFeedSheet: View {
    @EnvironmentObject private var discovery: DiscoveryModel
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Address", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(add)
                    PasteButton(payloadType: String.self) { found in
                        guard let first = found.first else { return }
                        Task { @MainActor in address = first.trimmingCharacters(in: .whitespacesAndNewlines) }
                    }
                } footer: {
                    Text("The address of an RSS or Atom feed, or of a site that has one.")
                }
                Section {
                    Button(action: add) {
                        HStack {
                            Text(working ? "Looking for the feed…" : "Follow")
                            Spacer()
                            if working { ProgressView() }
                        }
                    }
                    .disabled(working || address.isEmpty)
                    if let error { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Add a feed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func add() {
        guard !working, !address.isEmpty else { return }
        working = true
        error = nil
        Task {
            do {
                try await discovery.add(address)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            working = false
        }
    }
}
