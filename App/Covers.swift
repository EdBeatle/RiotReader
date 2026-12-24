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
    @State private var dating = false
    @Environment(\.theme) private var theme

    var body: some View {
        Button { if book.isReadable { model.openBook = book } } label: {
            VStack(alignment: .leading, spacing: 4) {
                CoverImage(item: .book(id: book.id, version: book.lastModified))
                    .opacity(book.isReadable ? 1 : 0.4)
                    .overlay(alignment: .bottom) { progressBar }
                    .overlay(alignment: .topTrailing) { badge }
                if showsSeries, let series = book.seriesTitle {
                    Text(series).font(.caption).foregroundStyle(theme.secondary).lineLimit(1)
                }
                Text(book.title).font(.subheadline.weight(.medium)).lineLimit(2)
                Text(book.isReadable ? "\(book.media.pagesCount) pages" : "Not a comic Komga can show")
                    .font(.caption)
                    .foregroundStyle(theme.secondary)
            }
            .foregroundStyle(theme.text)
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            ShelfButtons(item: .book(book))
            Button { dating = true } label: { Label("Set date finished", systemImage: "calendar") }
            if model.isDownloaded(book.id) || model.downloading[book.id] != nil {
                Button(role: .destructive) { model.deleteDownload(book.id) } label: { Label("Remove download", systemImage: "trash") }
            } else if book.isReadable {
                Button { model.download(book) } label: { Label("Download", systemImage: "arrow.down.circle") }
            }
            Button { Task { await model.mark(book, read: true) } } label: { Label("Mark as read", systemImage: "checkmark.circle") }
            Button { Task { await model.mark(book, read: false) } } label: { Label("Mark as unread", systemImage: "circle") }
        }
        .sheet(isPresented: $dating) { FinishDateSheet(book: book) }
    }

    @ViewBuilder private var progressBar: some View {
        if book.fractionRead > 0 {
            GeometryReader { area in
                Rectangle().fill(theme.progress).frame(width: area.size.width * book.fractionRead)
            }
            .frame(height: 4)
            .background(Color.black.opacity(0.4))
            .clipShape(RoundedRectangle(cornerRadius: 2))
        }
    }

    @ViewBuilder private var badge: some View {
        if let fraction = model.downloading[book.id] {
            ProgressView(value: fraction)
                .progressViewStyle(.circular)
                .padding(6)
                .background(.regularMaterial, in: Circle())
                .padding(6)
        } else if model.isDownloaded(book.id) {
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(theme.accent)
                .padding(3)
                .background(theme.background, in: Circle())
                .padding(6)
                .accessibilityLabel("Downloaded")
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
