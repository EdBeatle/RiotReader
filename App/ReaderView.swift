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
        .statusBarHidden(!showsControls)
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .task { await reader.load() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = settings.keepAwake }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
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
                               direction: reader.direction, fit: settings.fit, adjustments: settings.adjustments,
                               background: theme.pageHex, foreground: theme.secondaryHex,
                               tapZones: settings.tapZones, animated: settings.animateTurns),
            index: reader.index,
            images: reader.images,
            onMove: { reader.moved(to: $0) },
            onTap: { withAnimation(.easeOut(duration: 0.15)) { showsControls.toggle() } },
            onEnd: { withAnimation { reader.reachedEnd() } }
        )
        .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack(spacing: 16) {
            Button { dismiss() } label: { Label("Close", systemImage: "xmark").labelStyle(.iconOnly) }
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(reader.book.title).font(.headline).lineLimit(1)
                if let series = reader.book.seriesTitle {
                    Text(series).font(.caption).foregroundStyle(theme.secondary).lineLimit(1)
                }
            }
            Spacer()
            Button { showsOptions = true } label: { Label("Reading options", systemImage: "line.3.horizontal").labelStyle(.iconOnly) }
                .frame(width: 44, height: 44)
                .popover(isPresented: $showsOptions) {
                    ReaderOptions(reader: reader).frame(minWidth: 360, minHeight: 560)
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
    @EnvironmentObject private var settings: ReaderSettings
    // Held here while dragging, so pages are only redrawn on release.
    @State private var brightness = 0.0
    @State private var contrast = 1.0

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
            Section("Picture") {
                Toggle("Whiten yellowed paper", isOn: $settings.whiteBalance)
                VStack(alignment: .leading) {
                    Text("Brightness")
                    Slider(value: $brightness, in: -0.3...0.3, onEditingChanged: { if !$0 { settings.brightness = brightness } })
                        .accessibilityLabel("Brightness")
                }
                VStack(alignment: .leading) {
                    Text("Contrast")
                    Slider(value: $contrast, in: 0.7...1.5, onEditingChanged: { if !$0 { settings.contrast = contrast } })
                        .accessibilityLabel("Contrast")
                }
                Button("Reset picture") {
                    settings.whiteBalance = false
                    settings.brightness = 0
                    settings.contrast = 1
                    brightness = 0
                    contrast = 1
                }
            }
            Section("Theme") {
                Picker("Theme", selection: $settings.themeName) { ForEach(ThemeName.allCases) { Text($0.label).tag($0) } }
            }
        }
        .onAppear {
            brightness = settings.brightness
            contrast = settings.contrast
        }
    }
}
