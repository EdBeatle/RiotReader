import SwiftUI
import UIKit

struct ReaderView: View {
    @StateObject private var reader: ReaderModel
    @EnvironmentObject private var settings: ReaderSettings
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var showsControls = false
    @State private var showsOptions = false
    @State private var scrubbing: Double?
    @State private var dating = false
    @State private var snipping = false
    @StateObject private var screen = ScreenBrightness()
    @Environment(\.scenePhase) private var scenePhase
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
        .overlay(alignment: .bottom) { if showsControls && !reader.pages.isEmpty { bottomBar } }
        .overlay { if reader.atEnd { endCard } }
        .overlay {
            if snipping, reader.spreads.indices.contains(reader.index) {
                let pages = reader.spreads[reader.index].pages
                SnippetView(book: reader.book, pages: reader.direction == .rightToLeft ? pages.reversed() : pages,
                            images: reader.images) { snipping = false }
            }
        }
        .overlay { if screen.isShowing { BrightnessBadge(level: screen.level) } }
        .onChange(of: scenePhase) { _, phase in phase == .active ? screen.resume() : screen.pause() }
        .sheet(isPresented: $dating) { FinishDateSheet(book: reader.book) }
        .statusBarHidden(!showsControls)
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .task { await reader.load() }
        .onAppear { Awake.set("reader", settings.keepAwake) }
        .onDisappear {
            Awake.set("reader", false)
            screen.pause()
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
                if let moved { screen.change(by: moved * 1.6) } else { screen.settle() }
            }
        )
        .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack(spacing: 16) {
            Button { dismiss() } label: { Label("Close", systemImage: "xmark").labelStyle(.iconOnly) }
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(reader.book.title).font(.headline).lineLimit(1)
                if let series = reader.book.seriesLine {
                    Text(series).font(.caption).foregroundStyle(theme.secondary).lineLimit(1)
                }
            }
            Spacer()
            Button { snipping = true } label: { Label("Save page or panel", systemImage: "crop").labelStyle(.iconOnly) }
                .frame(width: 44, height: 44)
                .disabled(reader.spreads.isEmpty)
            Button { showsOptions = true } label: { Label("Reading options", systemImage: "line.3.horizontal").labelStyle(.iconOnly) }
                .frame(width: 44, height: 44)
                .popover(isPresented: $showsOptions) {
                    ReaderOptions(reader: reader, screen: screen).frame(minWidth: 360, minHeight: 560)
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .foregroundStyle(theme.text)
        .background(theme.surface.opacity(0.96))
    }

    private var bottomBar: some View {
        let count = reader.pages.count
        let shown = scrubbing.map { Int($0.rounded()) } ?? reader.currentPage
        return VStack(spacing: 8) {
            if scrubbing != nil {
                CoverImage(item: .page(book: reader.book.id, number: shown)).frame(height: 180)
            }
            HStack(spacing: 14) {
                Text("\(shown) of \(count)").font(.subheadline.monospacedDigit()).frame(minWidth: 90)
                if count > 1 {
                    Slider(value: Binding(get: { scrubbing ?? Double(reader.currentPage) }, set: { scrubbing = $0 }),
                           in: 1...Double(count), step: 1, onEditingChanged: { editing in
                        if !editing, let target = scrubbing {
                            reader.jump(toPage: Int(target.rounded()))
                            scrubbing = nil
                        }
                    })
                    // Manga runs the other way, and so should its slider.
                    .environment(\.layoutDirection, reader.direction == .rightToLeft ? .rightToLeft : .leftToRight)
                    .accessibilityLabel("Page")
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .foregroundStyle(theme.text)
        .background(theme.surface.opacity(0.96))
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
    @ObservedObject var screen: ScreenBrightness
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
                Slider(value: Binding(get: { screen.level }, set: { screen.set($0) }), in: 0...1)
                    .accessibilityLabel("Brightness")
            } header: {
                Text("Brightness")
            } footer: {
                Text("Or drag two fingers up or down on the page. Your iPad's own brightness returns when you close the book.")
            }
            Section("Theme") {
                Picker("Theme", selection: $settings.themeName) { ForEach(ThemeName.allCases) { Text($0.label).tag($0) } }
            }
        }
        .onAppear { screen.read() }
    }
}

/// The iPad's screen brightness while a book is open.
@MainActor
final class ScreenBrightness: ObservableObject {
    @Published private(set) var level = 0.5
    @Published private(set) var isShowing = false
    private var original: Double?       // set once the brightness has been changed here
    private var isPaused = false
    private var hide: Task<Void, Never>?

    private var display: UIScreen? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
    }

    func read() {
        if let display { level = Double(display.brightness) }
    }

    func set(_ value: Double) {
        guard let display else { return }
        if original == nil { original = Double(display.brightness) }
        level = min(1, max(0, value))
        display.brightness = CGFloat(level)
    }

    func change(by amount: Double) {
        if !isShowing { read() }        // it may have changed in Control Center
        hide?.cancel()
        isShowing = true
        set(level + amount)
    }

    /// Fades the indicator shortly after the fingers lift.
    func settle() {
        hide = Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if !Task.isCancelled { withAnimation { isShowing = false } }
        }
    }

    /// Puts the iPad's own brightness back when leaving the book or the app.
    func pause() {
        guard let original, !isPaused else { return }
        isPaused = true
        display?.brightness = CGFloat(original)
    }

    func resume() {
        guard isPaused, let display else { return }
        isPaused = false
        original = Double(display.brightness)
        display.brightness = CGFloat(level)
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
