import SwiftUI
import UniformTypeIdentifiers

/// A folder of local comics, by its place inside a source.
struct LocalFolder: Hashable, Identifiable {
    let source: String
    let path: [String]
    let name: String
    var id: String { ([source] + path).joined(separator: "/") }
}

struct DeviceView: View {
    enum Show: String, CaseIterable { case everything = "Everything", local = "Local files", downloaded = "Komga downloads" }

    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    @AppStorage("deviceShow") private var show = Show.everything
    @State private var picking = false
    @State private var unlinking: LocalSource?

    private var hasImports: Bool { model.comics.contains { $0.source == LocalSource.imported.id } }
    private var sources: [LocalSource] { (hasImports ? [LocalSource.imported] : []) + model.folders }

    var body: some View {
        ScrollView {
            if show != .downloaded { localSection }
            if show != .local { downloadSection }
        }
        .navigationTitle("On This iPad")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Show", selection: $show) {
                    ForEach(Show.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 400)
            }
            ToolbarItem(placement: .primaryAction) {
                if model.adding {
                    ProgressView()
                } else {
                    Button { picking = true } label: { Label("Add comics", systemImage: "plus") }
                }
            }
        }
        // One picker for both: folders get linked, files get copied in.
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder, .item], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await model.add(urls) }
            case .failure(let error): model.localMessage = error.localizedDescription
            }
        }
        .alert("On This iPad", isPresented: Binding(get: { model.localMessage != nil }, set: { if !$0 { model.localMessage = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.localMessage ?? "")
        }
        .confirmationDialog("Unlink “\(unlinking?.name ?? "")”?", isPresented: Binding(get: { unlinking != nil }, set: { if !$0 { unlinking = nil } }),
                            titleVisibility: .visible) {
            Button("Unlink folder", role: .destructive) {
                if let id = unlinking?.id { Task { await model.unlink(id) } }
            }
        } message: {
            Text("Its comics disappear from Riot Reader, but the files stay where they are. Your progress is kept in case you link it again.")
        }
        .refreshable { await model.scanLocal() }
        .task { await model.scanLocal() }
        .task(id: model.refresh) { await model.reloadDownloads() }
    }

    @ViewBuilder private var localSection: some View {
        heading("Local files", "folder")
        if sources.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Link a folder to read the comics inside it without copying them, or pick single files to copy them in.")
                    .foregroundStyle(theme.secondary)
                Button { picking = true } label: { Label("Add folder or files", systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        } else {
            CoverGrid {
                ForEach(sources) { source in
                    let folder = LocalFolder(source: source.id, path: [], name: source.name)
                    NavigationLink(value: folder) {
                        LocalFolderCard(folder: folder, problem: model.brokenFolders.contains(source.id))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if !source.isImported {
                            Button(role: .destructive) { unlinking = source } label: { Label("Unlink folder", systemImage: "minus.circle") }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var downloadSection: some View {
        heading("Downloaded from Komga", "arrow.down.circle")
        if let error = model.downloadError {
            Label(error, systemImage: "exclamationmark.triangle").padding(.horizontal, 20)
        }
        if model.downloads.isEmpty {
            Text("Touch and hold a book in a Komga library, then choose Download.")
                .foregroundStyle(theme.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
        } else {
            CoverGrid { ForEach(model.downloads) { BookCard(book: $0.book, showsSeries: true) } }
        }
    }

    private func heading(_ text: String, _ icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.title2.bold())
            .foregroundStyle(theme.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 20)
    }
}

struct LocalFolderCard: View {
    let folder: LocalFolder
    var problem = false
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme

    var body: some View {
        let inside = model.comics.filter { $0.source == folder.source && $0.folder.starts(with: folder.path) }
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if let cover = inside.first {
                    CoverImage(item: .book(id: cover.id, version: cover.book.lastModified))
                } else {
                    Rectangle().fill(theme.surface).aspectRatio(0.7071, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .overlay(alignment: .bottomLeading) {
                Image(systemName: problem ? "exclamationmark.triangle.fill" : "folder.fill")
                    .foregroundStyle(theme.badge ?? theme.accent)
                    .padding(8)
                    .background(theme.background, in: RoundedRectangle(cornerRadius: 6))
                    .padding(6)
            }
            Text(folder.name).font(.subheadline.weight(.medium)).lineLimit(2)
            Text(problem ? "Can't be opened. Link it again." : inside.count == 1 ? "1 comic" : "\(inside.count) comics")
                .font(.caption)
                .foregroundStyle(theme.secondary)
        }
        .foregroundStyle(theme.text)
        .contentShape(Rectangle())
    }
}

struct LocalFolderView: View {
    let folder: LocalFolder
    @EnvironmentObject private var model: AppModel

    private var inside: [LocalComic] { model.comics.filter { $0.source == folder.source && $0.folder.starts(with: folder.path) } }

    private var subfolders: [LocalFolder] {
        var seen: Set<String> = []
        return inside.compactMap { comic in
            guard comic.folder.count > folder.path.count else { return nil }
            let name = comic.folder[folder.path.count]
            return seen.insert(name).inserted ? LocalFolder(source: folder.source, path: folder.path + [name], name: name) : nil
        }
    }

    var body: some View {
        ScrollView {
            CoverGrid {
                ForEach(subfolders) { child in
                    NavigationLink(value: child) { LocalFolderCard(folder: child) }.buttonStyle(.plain)
                }
                ForEach(inside.filter { $0.folder == folder.path }) { BookCard(book: $0.book) }
            }
        }
        .overlay {
            if inside.isEmpty {
                Notice(title: "No comics here", icon: "folder",
                       message: "Riot Reader looks for CBZ, CBR, CB7, CBT, ZIP, RAR and PDF files. Pull down to look again.")
            }
        }
        .background { Backdrop() }
        .navigationTitle(folder.name)
        .refreshable { await model.scanLocal() }
    }
}
