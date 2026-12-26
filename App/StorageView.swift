import SwiftUI

/// Deletes comics from the iPad without losing what you've read.
@MainActor
enum Cleanup {
    /// Returns what went wrong, if anything did.
    static func delete(_ books: [Book], app: AppModel, shelves: Shelves, tracked: TrackedModel) async -> String? {
        var problems: [String] = []
        for book in books where !book.isLocal { app.deleteDownload(book.id) }
        let local = books.filter(\.isLocal)
        guard !local.isEmpty else { return nil }
        // Look this up first: once the files are gone, so is the match.
        let entries = await tracked.readEntries(of: Set(local.map(\.id)))
        var deleted: [Book] = []
        for book in local {
            do {
                try await app.local.delete(book.id)
                deleted.append(book)
            } catch {
                problems.append("\(book.title): \(error.localizedDescription)")
            }
        }
        let ids = Set(deleted.map(\.id))
        shelves.deleted(deleted)
        tracked.keepRead(entries.filter { ids.contains($0.key) }.flatMap(\.value))
        await app.scanLocal()
        app.progressChanged()
        return problems.isEmpty ? nil : problems.prefix(5).joined(separator: "\n")
    }

    /// Says plainly what will be gone, and from where.
    static func warning(_ books: [Book], app: AppModel) -> String {
        let sources = Set(books.compactMap { book in app.comics.first { $0.id == book.id }?.source })
        let linked = app.folders.filter { sources.contains($0.id) }.map { "“\($0.name)”" }
        var parts: [String] = []
        if !linked.isEmpty {
            parts.append("The files are deleted from \(linked.joined(separator: " and ")) itself, so any other app that uses that folder, such as Chunky, loses them too.")
        }
        if books.contains(where: { !$0.isLocal }) { parts.append("Komga downloads are only removed from this iPad and stay on your server.") }
        if books.contains(where: \.isLocal) { parts.append("This can't be undone. What you've read still counts in Stats and TBR.") }
        return parts.joined(separator: " ")
    }
}

/// What takes up space, and a way to clear it.
struct StorageView: View {
    enum Show: String, CaseIterable { case all = "Everything", finished = "Finished", unread = "Not finished" }
    enum Order: String, CaseIterable { case size = "Largest first", name = "Name" }

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var shelves: Shelves
    @EnvironmentObject private var tracked: TrackedModel
    @Environment(\.theme) private var theme
    @State private var show = Show.all
    @State private var order = Order.size
    @State private var picked: Set<String> = []
    @State private var downloads: [String: Int64] = [:]
    @State private var cache: Int64 = 0
    @State private var confirming = false
    @State private var deleting = false
    @State private var problem: String?

    private func size(_ book: Book) -> Int64 { book.isLocal ? book.sizeBytes ?? 0 : downloads[book.id] ?? 0 }
    private func text(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
    private func total(_ books: [Book]) -> Int64 { books.reduce(0) { $0 + size($1) } }

    private var all: [Book] { model.comics.map(\.book) + model.downloads.map(\.book) }

    private var shown: [Book] {
        let list = all.filter {
            switch show {
            case .all: return true
            case .finished: return $0.readProgress?.completed == true
            case .unread: return $0.readProgress?.completed != true
            }
        }
        switch order {
        case .size: return list.sorted { size($0) > size($1) }
        case .name: return list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }

    var body: some View {
        let list = shown, chosen = all.filter { picked.contains($0.id) }
        List {
            Section {
                line("Local comics", model.comics.count, total(model.comics.map(\.book)))
                line("Komga downloads", model.downloads.count, total(model.downloads.map(\.book)))
                HStack {
                    Text("Page cache").foregroundStyle(theme.text)
                    Spacer()
                    Text(text(cache)).foregroundStyle(theme.secondary)
                    Button("Clear") {
                        Task {
                            await model.store.clearCache()
                            cache = await model.store.cacheSize()
                        }
                    }
                    .buttonStyle(.bordered)
                }
            } footer: {
                Text("The page cache holds covers, previews and recently read pages. It clears itself when it gets big.")
            }
            .listRowBackground(theme.surface)
            Section {
                ForEach(list) { book in
                    Button { if picked.remove(book.id) == nil { picked.insert(book.id) } } label: { row(book) }
                }
            } header: {
                HStack {
                    Picker("Show", selection: $show) { ForEach(Show.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    Picker("Sort", selection: $order) { ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    Spacer()
                    Button(isAllPicked(list) ? "Deselect all" : "Select all") {
                        if isAllPicked(list) { picked = [] } else { picked = Set(list.map(\.id)) }
                    }
                    .disabled(list.isEmpty)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .textCase(nil)
            }
            .listRowBackground(theme.surface)
        }
        .scrollContentBackground(.hidden)
        .overlay {
            if all.isEmpty { Notice(title: "No comics on this iPad", icon: "internaldrive", message: "Local files and Komga downloads appear here.") }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !chosen.isEmpty {
                HStack(spacing: 14) {
                    Text("\(chosen.count) selected · \(text(total(chosen)))").foregroundStyle(theme.text)
                    Spacer()
                    if deleting {
                        ProgressView()
                    } else {
                        Button("Cancel") { picked = [] }
                        Button("Delete", role: .destructive) { confirming = true }.buttonStyle(.borderedProminent).tint(.red)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(theme.surface)
            }
        }
        .navigationTitle("Storage")
        // Never delete something that a filter has hidden.
        .onChange(of: show) { picked = [] }
        .confirmationDialog(chosen.count == 1 ? "Delete “\(chosen[0].title)”?" : "Delete \(chosen.count) comics?",
                            isPresented: $confirming, titleVisibility: .visible) {
            Button("Delete \(text(total(chosen)))", role: .destructive) { delete(chosen) }
        } message: {
            Text(Cleanup.warning(chosen, app: model))
        }
        .alert("Some files couldn't be deleted", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") {}
        } message: {
            Text(problem ?? "")
        }
        .task(id: model.downloads.count) {
            await model.syncLocal()
            downloads = await model.store.downloadSizes()
            cache = await model.store.cacheSize()
        }
    }

    private func isAllPicked(_ list: [Book]) -> Bool { !list.isEmpty && list.allSatisfy { picked.contains($0.id) } }

    private func line(_ title: String, _ count: Int, _ bytes: Int64) -> some View {
        HStack {
            Text(title).foregroundStyle(theme.text)
            Spacer()
            Text("\(count) · \(text(bytes))").foregroundStyle(theme.secondary)
        }
    }

    private func row(_ book: Book) -> some View {
        let isPicked = picked.contains(book.id)
        return HStack(spacing: 12) {
            Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .foregroundStyle(isPicked ? theme.accent : theme.secondary)
                .accessibilityLabel(isPicked ? "Selected" : "Not selected")
            ComicRow(cover: .book(id: book.id, version: book.lastModified), title: book.title,
                     detail: [place(book), state(book)].joined(separator: " · "))
            Text(text(size(book))).foregroundStyle(theme.secondary)
        }
    }

    private func place(_ book: Book) -> String {
        guard book.isLocal else { return "Komga download" }
        let source = model.comics.first { $0.id == book.id }?.source
        return model.folders.first { $0.id == source }?.name ?? "Imported"
    }

    private func state(_ book: Book) -> String {
        guard let progress = book.readProgress else { return "Unread" }
        return progress.completed ? "Finished" : "Reading"
    }

    private func delete(_ books: [Book]) {
        deleting = true
        Task {
            problem = await Cleanup.delete(books, app: model, shelves: shelves, tracked: tracked)
            picked = []
            deleting = false
        }
    }
}
