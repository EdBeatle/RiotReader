import SwiftUI
import UIKit

struct ReaderView: View {
    @StateObject private var reader: ReaderModel
    @EnvironmentObject private var settings: ReaderSettings
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var showsControls = false
    @State private var showsOptions = false
    @State private var dating = false
    @State private var snipping = false
    @StateObject private var dimmer = PageDimmer()
    @EnvironmentObject private var shelves: Shelves

    init(book: Book, app: AppModel) {
        _reader = StateObject(wrappedValue: ReaderModel(book: book, app: app))
    }

    var body: some View {
        GeometryReader { area in
            ZStack {
                theme.page.ignoresSafeArea()
                if let error = reader.error {
                    Notice(title: "Couldn't open this book", icon: "exclamationmark.triangle", message: error) {
                        Task { await reader.load() }
                    }
                } else if reader.spreads.isEmpty {
                    ProgressView()
                } else {
                    scroller
                }
            }
            .onChange(of: isDouble(area.size), initial: true) { _, value in reader.double = value }
        }
        .overlay(alignment: .top) { if showsControls || reader.spreads.isEmpty { topBar } }
        .overlay(alignment: .bottom) { if showsControls && !reader.pages.isEmpty { PageStrip(reader: reader) } }
        .overlay { if reader.atEnd { endCard } }
        .overlay {
            if snipping, reader.spreads.indices.contains(reader.index) {
                let pages = reader.spreads[reader.index].pages
                SnippetView(book: reader.book, pages: reader.direction == .rightToLeft ? pages.reversed() : pages,
                            images: reader.images) { snipping = false }
            }
        }
        .overlay { Color.black.opacity(1 - dimmer.level).ignoresSafeArea().allowsHitTesting(false) }
        .overlay { if dimmer.isShowing { BrightnessBadge(level: dimmer.level).allowsHitTesting(false) } }
        .onChange(of: showsControls) { _, shows in if shows { reader.preparePreviews(whole: true) } }
        .sheet(isPresented: $dating) { FinishDateSheet(book: reader.book) }
        .modifier(TorrentImportHost(isActive: true))
        .statusBarHidden(!showsControls)
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .task { await reader.load() }
        .onAppear { Awake.set("reader", settings.keepAwake) }
        .onDisappear {
            Awake.set("reader", false)
            Task { await reader.close() }
        }
    }

    private func isDouble(_ size: CGSize) -> Bool {
        switch settings.spreads {
        case .always: return true
        case .never: return false
        case .automatic: return size.width > size.height
        }
    }

    private var scroller: some View {
        PageScroller(
            layout: PageLayout(book: reader.book, pages: reader.pages, spreads: reader.spreads,
                               direction: reader.direction, fit: settings.fit,
                               autoSingle: settings.autoSingle, autoWide: settings.autoWide,
                               background: theme.pageHex, foreground: theme.secondaryHex,
                               tapZones: settings.tapZones, scrollFirst: settings.scrollFirst, animated: settings.animateTurns),
            index: reader.index,
            images: reader.images,
            onMove: { reader.moved(to: $0) },
            onTap: { withAnimation(.easeOut(duration: 0.15)) { showsControls.toggle() } },
            onEnd: { withAnimation { reader.reachedEnd() } },
            onPage: { reader.learned(page: $0, size: $1) },
            onBrightness: { moved in
                if let moved { dimmer.change(by: moved * 1.6) } else { dimmer.settle() }
            }
        )
        .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            roundButton("Close", "xmark") { dismiss() }
            VStack(alignment: .leading, spacing: 2) {
                Text(reader.book.title).font(.headline).lineLimit(1)
                if let series = reader.book.seriesLine {
                    Text(series).font(.caption).opacity(0.75).lineLimit(1)
                }
            }
            Spacer()
            roundButton("Save page or panel", "crop") { snipping = true }.disabled(reader.spreads.isEmpty)
            roundButton("Reading options", "ellipsis") { showsOptions = true }
                .popover(isPresented: $showsOptions) {
                    ReaderOptions(reader: reader, dimmer: dimmer).frame(minWidth: 360, minHeight: 560)
                }
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 26)
        .foregroundStyle(theme.isDark ? Color.white : Color.black)
        .background {
            let shade = theme.isDark ? Color.black : Color.white
            LinearGradient(colors: [shade.opacity(0.9), shade.opacity(0.65), shade.opacity(0)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }

    private func roundButton(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).labelStyle(.iconOnly).font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .background(.ultraThinMaterial, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    private var endCard: some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea().onTapGesture { reader.atEnd = false }
            VStack(spacing: 16) {
                if let next = reader.nextBook {
                    Text("Next in this series").font(.headline)
                    CoverImage(item: .book(id: next.id, version: next.lastModified)).frame(width: 170)
                    Text(next.title).multilineTextAlignment(.center).lineLimit(2)
                    Button("Read next") { Task { await reader.openNext() } }.buttonStyle(.borderedProminent)
                } else {
                    Text("You've reached the end").font(.headline)
                }
                AniListEnd(book: reader.book, isManga: reader.direction == .rightToLeft)
                Button { dating = true } label: {
                    Label(shelves.finishDay(reader.book.id).map { "Finished " + $0.date.formatted(date: .abbreviated, time: .omitted) }
                          ?? "Set date finished", systemImage: "calendar")
                }
                Button("Close book") { dismiss() }
                Button("Back to the page") { reader.atEnd = false }
            }
            .padding(28)
            .frame(maxWidth: 320)
            .foregroundStyle(theme.text)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 16))
        }
    }
}

struct ReaderOptions: View {
    @ObservedObject var reader: ReaderModel
    @ObservedObject var dimmer: PageDimmer
    @EnvironmentObject private var settings: ReaderSettings

    var body: some View {
        Form {
            Section("This series") {
                Picker("Direction", selection: $reader.direction) {
                    ForEach(Direction.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            Section("Layout") {
                Picker("Fit", selection: $settings.fit) { ForEach(FitMode.allCases, id: \.self) { Text($0.label).tag($0) } }
                    .disabled(reader.direction == .vertical)
                Picker("Two pages", selection: $settings.spreads) { ForEach(SpreadMode.allCases, id: \.self) { Text($0.label).tag($0) } }
                    .disabled(reader.direction == .vertical)
                Toggle("Shift pairs by one page", isOn: $reader.shifted)
                    .disabled(!reader.double || reader.direction == .vertical)
            }
            Section {
                Slider(value: Binding(get: { dimmer.level }, set: { dimmer.set($0) }), in: PageDimmer.darkest...1)
                    .accessibilityLabel("Brightness")
            } header: {
                Text("Brightness")
            } footer: {
                Text("Or drag two fingers up or down on the page. This only darkens the pages: at the far right they are as bright as your iPad is set to.")
            }
            Section("Theme") {
                Picker("Theme", selection: $settings.themeName) { ForEach(ThemeName.allCases) { Text($0.label).tag($0) } }
            }
        }
    }
}

/// Darkens the pages without touching the iPad's own brightness, so Control
/// Center and automatic brightness keep working as usual.
@MainActor
final class PageDimmer: ObservableObject {
    static let darkest = 0.15
    /// 1 is the iPad's own brightness.
    @Published private(set) var level = UserDefaults.standard.object(forKey: "pageBrightness") as? Double ?? 1
    @Published private(set) var isShowing = false
    private var hide: Task<Void, Never>?

    func set(_ value: Double) {
        level = min(1, max(Self.darkest, value))
        UserDefaults.standard.set(level, forKey: "pageBrightness")
    }

    func change(by amount: Double) {
        hide?.cancel()
        isShowing = true
        set(level + amount)
    }

    /// Fades the indicator shortly after the fingers lift.
    func settle() {
        hide?.cancel()
        hide = Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if !Task.isCancelled { withAnimation { isShowing = false } }
        }
    }
}

struct BrightnessBadge: View {
    let level: Double

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: level < 0.5 ? "sun.min.fill" : "sun.max.fill")
            ProgressView(value: level).frame(width: 160)
            Text("\(Int((level * 100).rounded()))%").monospacedDigit().frame(width: 52, alignment: .trailing)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(.regularMaterial, in: Capsule())
        .accessibilityHidden(true)
    }
}
