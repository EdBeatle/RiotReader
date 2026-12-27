import SwiftUI

/// Comics you added yourself, the series you track, and your AniList.
struct ReadingListView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var shelves: Shelves
    @EnvironmentObject private var releases: ReleaseModel
    @EnvironmentObject private var tracked: TrackedModel
    @EnvironmentObject private var anilist: AniListModel
    @Environment(\.theme) private var theme

    var body: some View {
        List {
            NavigationLink(value: Place.myComics) {
                folder("My Comics", "bookmark.fill", mine)
            }
            .listRowBackground(theme.surface)
            NavigationLink(value: Place.toBeRead) {
                folder("TBR", "bell.fill", series)
            }
            .listRowBackground(theme.surface)
            NavigationLink(value: Place.aniList) {
                folder("AniList", "character.book.closed.fill", manga)
            }
            .listRowBackground(theme.surface)
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("Reading List")
        .task { releases.update() }
        .task { await anilist.refresh() }
        .task(id: model.refresh) { await shelves.refresh(using: model) }
        .modifier(CountsTracked())
    }

    private var mine: String {
        let count = shelves.data.readingList.count
        return count == 0 ? "Comics you add from Komga and Local" : count == 1 ? "1 item from Komga or Local" : "\(count) items from Komga and Local"
    }

    private var manga: String {
        guard anilist.isSignedIn else { return "Your Plan to Read, and progress for manga" }
        return "\(anilist.media(.planning).count) planned · \(anilist.media(.current).count) reading"
    }

    private var series: String {
        let all = releases.tracked.compactMap { tracked.progress[$0.id] }
        guard !releases.tracked.isEmpty else { return "Series you track in Releases" }
        let waiting = all.reduce(0) { $0 + $1.out.count - $1.read }
        let count = releases.tracked.count == 1 ? "1 tracked series" : "\(releases.tracked.count) tracked series"
        return all.isEmpty ? count : count + " · \(waiting) left to read"
    }

    private func folder(_ title: String, _ icon: String, _ detail: String) -> some View {
        HStack(spacing: 16) {
            ZStack {
                Image(systemName: "folder.fill").font(.system(size: 46)).foregroundStyle(theme.accent)
                Image(systemName: icon).font(.callout).foregroundStyle(theme.background).padding(.top, 8)
            }
            .frame(width: 64, height: 60)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title3.bold()).foregroundStyle(theme.text)
                Text(detail).font(.subheadline).foregroundStyle(theme.secondary)
            }
        }
        .padding(.vertical, 8)
    }
}

/// Keeps the counts right while a screen that shows them is open.
struct CountsTracked: ViewModifier {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var releases: ReleaseModel
    @EnvironmentObject private var tracked: TrackedModel

    func body(content: Content) -> some View {
        content
            .task(id: model.refresh) { tracked.update() }
            .onChange(of: releases.tracked) { tracked.update() }
            .onChange(of: releases.history) { tracked.recount() }
            .onChange(of: model.comics) { tracked.recount() }
    }
}

struct MyComicsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var shelves: Shelves
    @EnvironmentObject private var selection: Selection
    @Environment(\.theme) private var theme

    var body: some View {
        List {
            ForEach(shelves.data.readingList) { item in
                HStack(spacing: 6) {
                    PickMark(pick: Pick(item))
                    row(item)
                }
                .listRowBackground(theme.surface)
            }
            .onMove { shelves.moveListed($0, $1) }
            .onDelete { shelves.removeListed($0) }
        }
        .scrollContentBackground(.hidden)
        .overlay {
            if shelves.data.readingList.isEmpty {
                Notice(title: "Nothing here yet", icon: "bookmark",
                       message: "Touch and hold a series or a book, then choose Add to Reading List.")
            }
        }
        .navigationTitle("My Comics")
        .toolbar {
            ToolbarItem(placement: .primaryAction) { SelectButton(items: shelves.data.readingList.map(Pick.init)) }
            ToolbarItem(placement: .primaryAction) {
                EditButton().disabled(shelves.data.readingList.isEmpty || selection.isOn)
            }
        }
        .task(id: model.refresh) { await shelves.refresh(using: model) }
    }

    @ViewBuilder private func row(_ item: SavedItem) -> some View {
        switch item {
        case .series(let series):
            SeriesLink(series: series) {
                ComicRow(cover: .series(id: series.id, version: series.lastModified), title: series.title,
                         detail: series.remaining == 0 ? "Finished" : "\(series.remaining) of \(series.booksCount) left to read")
            }
        case .book(let book):
            Button {
                if selection.isOn { selection.toggle(.book(book)) } else if book.isReadable { model.openBook = book }
            } label: {
                ComicRow(cover: .book(id: book.id, version: book.lastModified), title: book.title,
                         detail: [book.seriesLine, state(of: book)].compactMap { $0 }.joined(separator: " · "))
            }
        }
    }

    private func state(of book: Book) -> String {
        guard let progress = book.readProgress else { return "\(book.media.pagesCount) pages" }
        return progress.completed ? "Finished" : "Page \(progress.page) of \(book.media.pagesCount)"
    }
}

/// One folder for each tracked series.
struct ToBeReadView: View {
    @EnvironmentObject private var releases: ReleaseModel
    @EnvironmentObject private var tracked: TrackedModel
    @Environment(\.theme) private var theme

    private func series(_ state: TrackedProgress.State) -> [TrackedProgress] {
        releases.tracked.compactMap { tracked.progress[$0.id] }.filter { $0.state == state }
            .sorted { $0.series.name.localizedStandardCompare($1.series.name) == .orderedAscending }
    }

    var body: some View {
        List {
            section("Reading", series(.reading))
            section("Not started", series(.notStarted))
            section("Caught up", series(.caughtUp))
        }
        .scrollContentBackground(.hidden)
        .overlay {
            if releases.tracked.isEmpty {
                Notice(title: "No tracked series", icon: "bell", message: "Tap the bell on a series in Releases, or the magnifying glass above, and it appears here.")
            } else if tracked.progress.isEmpty {
                ProgressView()
            }
        }
        .navigationTitle("TBR")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { releases.searchText = ""; releases.isSearching = true } label: { Label("Find a series", systemImage: "magnifyingglass") }
            }
        }
        .modifier(CountsTracked())
    }

    @ViewBuilder private func section(_ title: String, _ list: [TrackedProgress]) -> some View {
        if !list.isEmpty {
            Section {
                ForEach(list) { item in
                    NavigationLink(value: Place.tracked(item.id)) { TrackedRow(item: item) }
                        .contextMenu {
                            Button(role: .destructive) { releases.toggle(item.series) } label: { Label("Stop tracking", systemImage: "bell.slash") }
                        }
                }
            } header: {
                Text(title)
            }
            .listRowBackground(theme.surface)
        }
    }
}

struct TrackedRow: View {
    let item: TrackedProgress
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 14) {
            EntryCover(entry: item.next ?? item.entries.last)
            VStack(alignment: .leading, spacing: 5) {
                Text(item.series.name).foregroundStyle(theme.text).lineLimit(2)
                Text(detail).font(.subheadline).foregroundStyle(theme.secondary).lineLimit(1)
                ProgressView(value: item.fraction).tint(theme.progress).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
    }

    private var detail: String {
        var parts = [item.out.isEmpty ? "Not out yet" : "\(item.read) of \(item.out.count) read"]
        if let next = item.next, !item.out.isEmpty {
            parts.append("Next: \(next.label)")
        } else if let coming = item.upcoming, let day = coming.day {
            parts.append("\(coming.label) on \(day.date.formatted(date: .abbreviated, time: .omitted))")
        }
        return parts.joined(separator: " · ")
    }
}

/// Your copy's cover, or the publisher's if you don't have one.
struct EntryCover: View {
    let entry: TrackedEntry?

    var body: some View {
        if let copy = entry?.copy {
            CoverImage(item: .book(id: copy.id, version: copy.lastModified)).frame(width: 50)
        } else {
            ReleaseCover(urls: entry?.release?.covers ?? [])
        }
    }
}

/// Every issue or volume of a tracked series, with what you've read.
struct TrackedSeriesView: View {
    let id: String
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var releases: ReleaseModel
    @EnvironmentObject private var tracked: TrackedModel
    @EnvironmentObject private var selection: Selection
    @Environment(\.theme) private var theme
    @State private var choosing = false

    private var item: TrackedProgress? { tracked.progress[id] }

    var body: some View {
        List {
            if let item {
                header(item).listRowBackground(Color.clear)
                Section {
                    ForEach(item.entries) { entry in
                        row(entry, in: item).listRowBackground(theme.surface)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .overlay {
            if let item, item.entries.isEmpty {
                Notice(title: "Nothing listed yet", icon: "calendar",
                       message: item.series.kind == .comic && !releases.hasMetron
                           ? "Connect Metron in Releases to see its issues." : "If you have it already, use Choose comics in the menu.")
            } else if item == nil {
                Notice(title: "Not tracked", icon: "bell.slash", message: "Track this series in Releases to follow it here.")
            }
        }
        .navigationTitle(item?.series.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { SelectButton(items: (item?.out ?? []).map(Pick.entry)) }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { choosing = true } label: { Label("Choose comics", systemImage: "books.vertical") }
                    if let item {
                        Button(role: .destructive) { releases.toggle(item.series) } label: { Label("Stop tracking", systemImage: "bell.slash") }
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
        }
        .sheet(isPresented: $choosing) { if let item { ChooseComicsSheet(series: item.series) } }
        .modifier(CountsTracked())
    }

    private func header(_ item: TrackedProgress) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(item.out.isEmpty ? "Not out yet" : "\(item.read) of \(item.out.count) read").font(.title2.bold()).foregroundStyle(theme.text)
            ProgressView(value: item.fraction).tint(theme.progress).accessibilityHidden(true)
            if let coming = item.upcoming, let day = coming.day {
                Text("\(coming.label) comes out on \(day.date.formatted(date: .long, time: .omitted))").foregroundStyle(theme.secondary)
            }
            if let next = item.next, let copy = next.copy, copy.isReadable, !selection.isOn {
                Button { model.openBook = copy } label: {
                    Label(next.isStarted ? "Continue \(next.label)" : "Read \(next.label)", systemImage: "book")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.vertical, 8)
    }

    private func row(_ entry: TrackedEntry, in item: TrackedProgress) -> some View {
        HStack(spacing: 14) {
            if entry.isOut { PickMark(pick: .entry(entry)) }
            Button {
                if selection.isOn { if entry.isOut { selection.toggle(.entry(entry)) } } else if let copy = entry.copy, copy.isReadable { model.openBook = copy }
            } label: {
                HStack(spacing: 14) {
                    EntryCover(entry: entry).opacity(entry.isRead ? 0.5 : 1)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.label).foregroundStyle(theme.text)
                        Text(detail(entry)).font(.subheadline).foregroundStyle(theme.secondary)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if entry.isOut && !selection.isOn {
                Button { mark([entry], read: !entry.isRead) } label: {
                    Label(entry.isRead ? "Mark as unread" : "Mark as read", systemImage: entry.isRead ? "checkmark.circle.fill" : "circle")
                        .labelStyle(.iconOnly)
                        .font(.title2)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(entry.isRead ? theme.accent : theme.secondary)
            }
        }
        .contextMenu {
            if entry.isOut {
                Button { mark(item.out.prefix { $0.id != entry.id } + [entry], read: true) } label: {
                    Label("Mark all up to here as read", systemImage: "checkmark.circle")
                }
            }
        }
    }

    private func mark(_ entries: [TrackedEntry], read: Bool) {
        // Leave out what's already right, so finished comics keep their dates.
        Task { await tracked.mark(entries.filter { $0.isRead != read || (!read && $0.isStarted) }, read: read) }
    }

    private func detail(_ entry: TrackedEntry) -> String {
        if !entry.isOut {
            return entry.day.map { "Out \($0.date.formatted(date: .long, time: .omitted))" } ?? "Not out yet"
        }
        if entry.isRead { return "Read" }
        guard let copy = entry.copy else { return "Not in your library" }
        if let progress = copy.readProgress { return "Page \(progress.page) of \(copy.media.pagesCount)" }
        return copy.isLocal ? "On this iPad or in the cloud" : "In Komga"
    }
}

/// Picks which of your comics belong to a tracked series, when the names differ.
struct ChooseComicsSheet: View {
    let series: ReleaseSeries
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var tracked: TrackedModel
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<String> = []
    @State private var text = ""
    @State private var local: [(id: String, title: String, count: Int)] = []

    private func matches(_ title: String) -> Bool { text.isEmpty || title.localizedCaseInsensitiveContains(text) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("Match by name automatically") {
                        tracked.link(series.id, to: nil)
                        dismiss()
                    }
                } footer: {
                    Text("Or tick the comics that belong to \(series.name).")
                }
                .listRowBackground(theme.surface)
                Section {
                    ForEach(local.filter { matches($0.title) }, id: \.id) { row($0.id, $0.title, $0.count) }
                } header: {
                    Text("Local and Cloud")
                }
                .listRowBackground(theme.surface)
                Section {
                    ForEach(tracked.komgaSeries.filter { matches($0.title) }) { row("komga:\($0.id)", $0.title, $0.booksCount) }
                } header: {
                    Text("Komga")
                }
                .listRowBackground(theme.surface)
            }
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .navigationTitle("Choose comics")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $text, prompt: "Series")
            .autocorrectionDisabled()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        tracked.link(series.id, to: chosen)
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            chosen = tracked.sources(of: series)
            let books = model.comics.map(\.book) + model.cloudBooks
            local = Dictionary(grouping: books) { TrackedMatch.key($0.seriesTitle ?? $0.title) }
                .map { ("local:" + $0.key, $0.value.first?.seriesTitle ?? $0.key, $0.value.count) }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    private func row(_ id: String, _ title: String, _ count: Int) -> some View {
        Button { if chosen.remove(id) == nil { chosen.insert(id) } } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).foregroundStyle(theme.text)
                    Text(count == 1 ? "1 comic" : "\(count) comics").font(.subheadline).foregroundStyle(theme.secondary)
                }
                Spacer()
                Image(systemName: chosen.contains(id) ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(chosen.contains(id) ? theme.accent : theme.secondary)
                    .accessibilityLabel(chosen.contains(id) ? "Selected" : "Not selected")
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
