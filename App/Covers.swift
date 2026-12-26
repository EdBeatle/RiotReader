import SwiftUI
import UIKit

struct CoverImage: View {
    let item: ThumbnailItem
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    @State private var image: UIImage?

    var body: some View {
        Rectangle()
            .fill(theme.surface)
            .aspectRatio(0.7071, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .task(id: item) {
                let loaded = try? await model.images.cover(item)
                if !Task.isCancelled { image = loaded }
            }
            .accessibilityHidden(true)
    }
}

struct SeriesCard: View {
    let series: Series
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            CoverImage(item: .series(id: series.id, version: series.lastModified))
                .overlay(alignment: .topTrailing) {
                    if series.remaining > 0 {
                        Text("\(series.remaining) NEW")
                            .font(.caption.bold())
                            .foregroundStyle(theme.background)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(theme.badge ?? theme.accent, in: Capsule())
                            .padding(6)
                    }
                }
                .overlay(alignment: .topLeading) { PickMark(pick: .series(series)) }
            Text(series.title).font(.subheadline.weight(.medium)).lineLimit(2)
            Text(series.booksCount == 1 ? "1 book" : "\(series.booksCount) books")
                .font(.caption)
                .foregroundStyle(theme.secondary)
        }
        .foregroundStyle(theme.text)
        .contentShape(Rectangle())
        .contextMenu {
            ShelfButtons(item: .series(series))
            Button { Task { await model.mark(series, read: true) } } label: { Label("Mark as read", systemImage: "checkmark.circle") }
            Button { Task { await model.mark(series, read: false) } } label: { Label("Mark as unread", systemImage: "circle") }
        }
    }
}

struct BookCard: View {
    let book: Book
    var showsSeries = false
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var selection: Selection
    @Environment(\.theme) private var theme

    var body: some View {
        Button {
            if selection.isOn { selection.toggle(.book(book)) } else if book.isReadable { model.openBook = book }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                CoverImage(item: .book(id: book.id, version: book.lastModified))
                    .opacity(book.isReadable ? 1 : 0.4)
                    .overlay(alignment: .bottom) { ReadingBar(book: book) }
                    .overlay(alignment: .topTrailing) { PlaceBadge(book: book) }
                    .overlay(alignment: .topLeading) { PickMark(pick: .book(book)) }
                if showsSeries, let series = book.seriesLine {
                    Text(series).font(.caption).foregroundStyle(theme.secondary).lineLimit(1)
                }
                Text(book.title).font(.subheadline.weight(.medium)).lineLimit(2)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(theme.secondary)
            }
            .foregroundStyle(theme.text)
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(BookActions(book: book))
    }

    private var detail: String {
        if book.isLocal {
            let size = ByteCountFormatter.string(fromByteCount: book.sizeBytes ?? 0, countStyle: .file)
            return "\(book.media.mediaType ?? "") · \(size)"
        }
        return book.isReadable ? "\(book.media.pagesCount) pages" : "Not a comic Komga can show"
    }
}

/// How far a book has been read, along the bottom of its cover.
struct ReadingBar: View {
    let book: Book
    @Environment(\.theme) private var theme

    var body: some View {
        if book.fractionRead > 0 {
            GeometryReader { area in
                Rectangle().fill(theme.progress).frame(width: area.size.width * book.fractionRead)
            }
            .frame(height: 4)
            .background(Color.black.opacity(0.4))
        }
    }
}

/// Shows whether a book is a local file or a Komga download.
struct PlaceBadge: View {
    let book: Book
    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme

    var body: some View {
        if let fraction = model.downloading[book.id] {
            ProgressView(value: fraction)
                .progressViewStyle(.circular)
                .padding(6)
                .background(.regularMaterial, in: Circle())
                .padding(6)
        } else if model.isDownloaded(book.id) {
            mark("arrow.down.circle.fill", theme.accent, "Downloaded from Komga")
        } else if book.isLocal && !model.comics.contains(where: { $0.id == book.id }) {
            mark("icloud.circle.fill", theme.accent, "In the cloud")
        } else if book.isLocal {
            mark("folder.circle.fill", theme.badge ?? theme.accent, "Local file")
        }
    }

    private func mark(_ icon: String, _ color: Color, _ label: String) -> some View {
        Image(systemName: icon)
            .foregroundStyle(color)
            .padding(3)
            .background(theme.background, in: Circle())
            .padding(6)
            .accessibilityLabel(label)
    }
}

/// The touch-and-hold menu of a book, wherever its cover appears.
struct BookActions: ViewModifier {
    let book: Book
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var shelves: Shelves
    @EnvironmentObject private var tracked: TrackedModel
    @State private var dating = false
    @State private var deleting = false

    func body(content: Content) -> some View {
        content
        .contextMenu {
            ShelfButtons(item: .book(book))
            Button { dating = true } label: { Label("Set date finished", systemImage: "calendar") }
            if model.comics.contains(where: { $0.id == book.id }) {
                Button(role: .destructive) { deleting = true } label: { Label("Delete from iPad", systemImage: "trash") }
            }
            if model.isDownloaded(book.id) || model.downloading[book.id] != nil {
                Button(role: .destructive) { model.deleteDownload(book.id) } label: { Label("Remove download", systemImage: "trash") }
            } else if book.isReadable && !book.isLocal {
                Button { model.download(book) } label: { Label("Download", systemImage: "arrow.down.circle") }
            }
            Button { Task { await model.mark(book, read: true) } } label: { Label("Mark as read", systemImage: "checkmark.circle") }
            Button { Task { await model.mark(book, read: false) } } label: { Label("Mark as unread", systemImage: "circle") }
        }
        .sheet(isPresented: $dating) { FinishDateSheet(book: book) }
        .confirmationDialog("Delete “\(book.title)”?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete from iPad", role: .destructive) {
                Task { model.localMessage = await Cleanup.delete([book], app: model, shelves: shelves, tracked: tracked) }
            }
        } message: {
            Text(Cleanup.warning([book], app: model))
        }
    }
}

struct CoverGrid<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 200), spacing: 18, alignment: .top)],
                  alignment: .leading, spacing: 22) {
            content
        }
        .padding(20)
    }
}

/// Shown instead of a list that is empty or could not load.
struct Notice: View {
    let title: String
    let icon: String
    var message: String?
    var retry: (() -> Void)?

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            if let message { Text(message) }
        } actions: {
            if let retry { Button("Try again", action: retry) }
        }
    }
}
