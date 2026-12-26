import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum Arrange: String, CaseIterable { case series = "By series", folder = "By folder", none = "All together" }
enum LocalShow: String, CaseIterable { case everything = "Everything", files = "Local files", downloads = "Komga downloads" }

/// Comics on the iPad, in collapsible rows by series.
struct LocalView: View {
    /// What the rows are built from; they are only rebuilt when this changes.
    private struct Source: Equatable {
        var comics: [LocalComic]
        var downloads: [Book]
        var arrange: Arrange
        var show: LocalShow
        var search: String
    }

    let search: String
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    @AppStorage("localArrange") private var arrange = Arrange.series
    @AppStorage("localShow") private var show = LocalShow.everything
    @State private var groups: [ComicGroup] = []
    @State private var reading: [Book] = []
    @State private var collapsed = Set(UserDefaults.standard.stringArray(forKey: "collapsed") ?? [])

    private var source: Source {
        Source(comics: model.comics, downloads: model.downloads.map(\.book), arrange: arrange, show: show,
               search: search.trimmingCharacters(in: .whitespaces))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                if let error = model.downloadError, show != .files {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(theme.text).padding(.horizontal, 20)
                }
                ForEach(model.folders.filter { model.brokenFolders.contains($0.id) }) { folder in
                    Label("Can't open “\(folder.name)”. Link it again from the + menu.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(theme.text)
                        .padding(.horizontal, 20)
                }
                if !reading.isEmpty {
                    GroupRow(group: ComicGroup(id: "reading", title: "Continue reading", books: reading), showsStatus: false,
                             isOpen: !collapsed.contains("reading")) { toggle("reading") }
                }
                if arrange == .none {
                    CoverGrid { ForEach(groups.flatMap(\.books)) { BookCard(book: $0) } }
                } else {
                    ForEach(groups) { group in
                        // A search opens every match.
                        GroupRow(group: group, isOpen: !search.isEmpty || !collapsed.contains(group.id)) { toggle(group.id) }
                    }
                }
            }
            .padding(.vertical, 20)
        }
        .overlay { if groups.isEmpty { emptyNotice } }
        .refreshable { await model.scanLocal() }
        .task { await model.scanLocal() }
        .task(id: model.refresh) { await model.reloadDownloads() }
        .onChange(of: source, initial: true) { _, new in rebuild(new) }
        .alert("Local library", isPresented: Binding(get: { model.localMessage != nil }, set: { if !$0 { model.localMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.localMessage ?? "")
        }
    }

    @ViewBuilder private var emptyNotice: some View {
        if model.adding {
            ProgressView("Adding comics…")
        } else if !search.isEmpty {
            Notice(title: "No results for “\(search)”", icon: "magnifyingglass")
        } else if model.comics.isEmpty && model.downloads.isEmpty {
            Notice(title: "No comics on this iPad yet", icon: "books.vertical",
                   message: "Tap + to link a folder, such as Chunky's, or to copy in single files. Komga downloads appear here too.")
        } else {
            Notice(title: "Nothing to show", icon: "books.vertical", message: "Choose Everything in the menu at the top left.")
        }
    }

    private func toggle(_ id: String) {
        withAnimation(.easeOut(duration: 0.2)) {
            if collapsed.remove(id) == nil { collapsed.insert(id) }
        }
        UserDefaults.standard.set(Array(collapsed), forKey: "collapsed")
    }

    private func rebuild(_ source: Source) {
        func matches(_ book: Book) -> Bool {
            source.search.isEmpty || book.title.localizedCaseInsensitiveContains(source.search)
                || (book.seriesTitle ?? "").localizedCaseInsensitiveContains(source.search)
        }
        let files = source.show == .downloads ? [] : source.comics.filter { matches($0.book) }
        let downloads = source.show == .files ? [] : source.downloads.filter(matches)
        let books = files.map(\.book) + downloads

        switch source.arrange {
        case .series, .none:
            groups = ComicGroup.bySeries(books)
        case .folder:
            var order: [String] = []
            var members: [String: ComicGroup] = [:]
            for comic in files {
                let id = "folder/" + ([comic.source] + comic.folder).joined(separator: "/")
                if members[id] == nil {
                    order.append(id)
                    let root = model.folders.first { $0.id == comic.source }?.name ?? LocalSource.imported.name
                    members[id] = ComicGroup(id: id, title: comic.folder.isEmpty ? root : comic.folder.joined(separator: " / "), books: [])
                }
                members[id]?.books.append(comic.book)
            }
            groups = order.compactMap { members[$0] }
            if !downloads.isEmpty {
                groups.append(ComicGroup(id: "folder/downloads", title: "Downloaded from Komga", books: downloads))
            }
        }
        func date(_ book: Book) -> Date { book.readProgress?.lastModified.flatMap(ProgressSync.date(from:)) ?? .distantPast }
        reading = source.search.isEmpty
            ? books.filter { $0.readProgress?.completed == false }.sorted { date($0) > date($1) }
            : []
    }
}

/// A heading with a row of whole covers beneath it.
struct GroupRow: View {
    let group: ComicGroup
    var showsStatus = true
    let isOpen: Bool
    let toggle: () -> Void
    @EnvironmentObject private var selection: Selection
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Button(action: toggle) {
                    HStack(spacing: 12) {
                        Image(systemName: "arrowtriangle.down.fill")
                            .font(.caption)
                            .foregroundStyle(theme.secondary)
                            .rotationEffect(.degrees(isOpen ? 0 : -90))
                        Text(group.title.uppercased())
                            .font(.system(size: 25, weight: .heavy))
                            .fontWidth(.condensed)
                            .foregroundStyle(theme.text.opacity(0.85))
                            .lineLimit(1)
                        Spacer()
                        if showsStatus {
                            Text(status.uppercased())
                                .font(.system(size: 18, weight: .bold))
                                .fontWidth(.condensed)
                                .foregroundStyle(theme.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(group.title), \(showsStatus ? status : "")")
                .accessibilityHint(isOpen ? "Collapses the row" : "Expands the row")
                if selection.isOn {
                    let picks = group.books.map(Pick.book)
                    Button(selection.containsAll(picks) ? "Deselect all" : "Select all") { selection.toggleAll(picks) }
                }
            }
            .padding(.horizontal, 20)
            if isOpen {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(group.books) { CoverTile(book: $0, showsTitle: !showsStatus) }
                    }
                    .padding(.horizontal, 20)
                }
                .frame(height: 268)
            }
        }
    }

    private var status: String {
        if group.finished == group.books.count { return "Read" }
        if group.finished > 0 { return "\(group.finished) of \(group.books.count) read" }
        return group.isStarted ? "Reading" : "Unread"
    }
}

/// An uncropped cover at a fixed height.
struct CoverTile: View {
    let book: Book
    /// The title instead of just the number, for rows that mix series.
    let showsTitle: Bool
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var selection: Selection
    @Environment(\.theme) private var theme
    @State private var image: UIImage?

    private static let height: CGFloat = 240

    var body: some View {
        Button {
            if selection.isOn { selection.toggle(.book(book)) } else if book.isReadable { model.openBook = book }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit()
                    } else {
                        Rectangle().fill(theme.surface).frame(width: Self.height * 0.66)
                    }
                }
                .frame(height: Self.height)
                .overlay(alignment: .bottom) { ReadingBar(book: book) }
                .overlay(alignment: .topTrailing) { PlaceBadge(book: book) }
                .overlay(alignment: .topLeading) { PickMark(pick: .book(book)) }
                .clipShape(RoundedRectangle(cornerRadius: 3))
                Text(showsTitle ? book.title : book.metadata.number ?? "")
                    .font(.caption)
                    .foregroundStyle(theme.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: Self.height * 0.66, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(BookActions(book: book))
        .accessibilityLabel(book.title)
        .task(id: ThumbnailItem.book(id: book.id, version: book.lastModified)) {
            let loaded = try? await model.images.cover(.book(id: book.id, version: book.lastModified))
            if !Task.isCancelled { image = loaded }
        }
    }
}

/// Sorting, filtering and search for the local library.
struct LocalFilters: View {
    @Binding var search: String
    @Environment(\.theme) private var theme
    @AppStorage("localArrange") private var arrange = Arrange.series
    @AppStorage("localShow") private var show = LocalShow.everything

    var body: some View {
        HStack(spacing: 10) {
            Menu {
                Picker("Arrange", selection: $arrange) { ForEach(Arrange.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                Picker("Show", selection: $show) { ForEach(LocalShow.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            } label: {
                Label("Arrange and filter", systemImage: "line.3.horizontal.decrease.circle").labelStyle(.iconOnly).font(.title2)
                    .frame(width: 40, height: 44)
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(theme.secondary)
                TextField("Search", text: $search).autocorrectionDisabled().foregroundStyle(theme.text)
                if !search.isEmpty {
                    Button { search = "" } label: { Label("Clear search", systemImage: "xmark.circle.fill").labelStyle(.iconOnly) }
                        .foregroundStyle(theme.secondary)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .frame(maxWidth: 150)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

/// Adds comics and manages linked folders.
struct AddMenu: View {
    let openStorage: () -> Void
    @EnvironmentObject private var model: AppModel
    @State private var picking = false
    @State private var unlinking: LocalSource?

    var body: some View {
        Menu {
            Button { picking = true } label: { Label("Add folder or files", systemImage: "folder.badge.plus") }
            Button { Task { await model.scanLocal() } } label: { Label("Look for new comics", systemImage: "arrow.clockwise") }
            Button(action: openStorage) { Label("Manage storage", systemImage: "internaldrive") }
            if !model.folders.isEmpty {
                Section("Linked folders") {
                    ForEach(model.folders) { folder in
                        Button(role: .destructive) { unlinking = folder } label: {
                            Label("Unlink “\(folder.name)”", systemImage: "minus.circle")
                        }
                    }
                }
            }
        } label: {
            Label("Add comics", systemImage: "plus").labelStyle(.iconOnly).font(.title3).frame(width: 37, height: 44)
        }
        .disabled(model.adding)
        // One picker for both: folders get linked, files get copied in.
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder, .item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await model.add(urls) }
            case .failure(let error): model.localMessage = error.localizedDescription
            }
        }
        .confirmationDialog("Unlink “\(unlinking?.name ?? "")”?",
                            isPresented: Binding(get: { unlinking != nil }, set: { if !$0 { unlinking = nil } }),
                            titleVisibility: .visible) {
            Button("Unlink folder", role: .destructive) {
                if let id = unlinking?.id { Task { await model.unlink(id) } }
            }
        } message: {
            Text("Its comics disappear from Riot Reader, but the files stay where they are. Your progress is kept in case you link it again.")
        }
    }
}
