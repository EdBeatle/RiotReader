import SwiftUI

/// Something that can be ticked and marked as read.
enum Pick: Hashable {
    case series(Series)
    case book(Book)
    case entry(TrackedEntry)

    var id: String {
        switch self {
        case .series(let series): return "series-\(series.id)"
        case .book(let book): return "book-\(book.id)"
        case .entry(let entry): return "entry-\(entry.id)"
        }
    }

    init(_ item: SavedItem) {
        switch item {
        case .series(let series): self = .series(series)
        case .book(let book): self = .book(book)
        }
    }
}

/// Choosing several comics at once, on any screen with covers.
@MainActor
final class Selection: ObservableObject {
    @Published private(set) var isOn = false
    @Published private(set) var picks: [String: Pick] = [:]
    @Published private(set) var isMarking = false

    func start() { isOn = true }
    func stop() {
        isOn = false
        picks = [:]
    }

    func contains(_ pick: Pick) -> Bool { picks[pick.id] != nil }
    func containsAll(_ list: [Pick]) -> Bool { !list.isEmpty && list.allSatisfy(contains) }

    func toggle(_ pick: Pick) {
        if picks.removeValue(forKey: pick.id) == nil { picks[pick.id] = pick }
    }

    /// Ticks everything, or unticks it if it was all ticked.
    func toggleAll(_ list: [Pick]) {
        let remove = containsAll(list)
        for pick in list { picks[pick.id] = remove ? nil : pick }
    }

    func mark(read: Bool, app: AppModel, tracked: TrackedModel) async {
        var series: [Series] = [], books: [Book] = [], entries: [TrackedEntry] = []
        for pick in picks.values {
            switch pick {
            case .series(let item): series.append(item)
            case .book(let item): books.append(item)
            case .entry(let item): entries.append(item)
            }
        }
        isMarking = true
        if !entries.isEmpty { await tracked.mark(entries, read: read) }
        if !series.isEmpty || !books.isEmpty { await app.mark(books, series: series, read: read) }
        isMarking = false
        stop()
    }
}

/// "Select" in a toolbar; "Select all" once selecting.
struct SelectButton: View {
    let items: [Pick]
    @EnvironmentObject private var selection: Selection

    var body: some View {
        if selection.isOn {
            Button(selection.containsAll(items) ? "Deselect all" : "Select all") { selection.toggleAll(items) }
        } else {
            Button { selection.start() } label: { Label("Select", systemImage: "checkmark.circle") }.disabled(items.isEmpty)
        }
    }
}

/// The bar at the bottom while selecting.
struct SelectionBar: View {
    @EnvironmentObject private var selection: Selection
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var tracked: TrackedModel
    @EnvironmentObject private var shelves: Shelves
    @Environment(\.theme) private var theme
    @State private var confirming = false

    /// The ticked comics that take up space on the iPad.
    private var stored: [Book] {
        let ids = Set(model.comics.map(\.id) + model.downloads.map(\.id))
        return selection.picks.values.compactMap { if case .book(let book) = $0, ids.contains(book.id) { return book } else { return nil } }
    }

    var body: some View {
        let stored = self.stored
        return HStack(spacing: 14) {
            Text(selection.picks.isEmpty ? "Tap comics to select them" : "\(selection.picks.count) selected")
                .foregroundStyle(theme.text)
                .lineLimit(1)
            Spacer()
            if selection.isMarking {
                ProgressView()
            } else {
                if !stored.isEmpty {
                    Button("Delete from iPad", role: .destructive) { confirming = true }.buttonStyle(.bordered).tint(.red)
                }
                Button("Mark as read") { mark(true) }.buttonStyle(.borderedProminent).disabled(selection.picks.isEmpty)
                Button("Mark as unread") { mark(false) }.buttonStyle(.bordered).disabled(selection.picks.isEmpty)
            }
            Button("Done") { selection.stop() }.disabled(selection.isMarking)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(theme.surface)
        .confirmationDialog(stored.count == 1 ? "Delete “\(stored[0].title)”?" : "Delete \(stored.count) comics?",
                            isPresented: $confirming, titleVisibility: .visible) {
            Button("Delete from iPad", role: .destructive) {
                Task { model.localMessage = await Cleanup.delete(stored, app: model, shelves: shelves, tracked: tracked) }
                selection.stop()
            }
        } message: {
            Text(Cleanup.warning(stored, app: model))
        }
    }

    private func mark(_ read: Bool) { Task { await selection.mark(read: read, app: model, tracked: tracked) } }
}

/// The tick on a cover while selecting.
struct PickMark: View {
    let pick: Pick
    @EnvironmentObject private var selection: Selection
    @Environment(\.theme) private var theme

    var body: some View {
        if selection.isOn {
            let isPicked = selection.contains(pick)
            Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .foregroundStyle(isPicked ? theme.accent : theme.text)
                .background(theme.background, in: Circle())
                .padding(6)
                .accessibilityLabel(isPicked ? "Selected" : "Not selected")
        }
    }
}

/// Opens a series, or ticks it while selecting.
struct SeriesLink<Content: View>: View {
    let series: Series
    @ViewBuilder let content: Content
    @EnvironmentObject private var selection: Selection

    var body: some View {
        if selection.isOn {
            Button { selection.toggle(.series(series)) } label: { content }
        } else {
            NavigationLink(value: series) { content }
        }
    }
}
