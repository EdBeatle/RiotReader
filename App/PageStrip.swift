import SwiftUI
import UIKit

/// The row of page previews and the progress bar at the bottom of the reader.
struct PageStrip: View {
    @ObservedObject var reader: ReaderModel
    @Environment(\.theme) private var theme
    /// The page under the finger on the bar. Gesture state clears itself however
    /// the drag ends, so the bar can never get stuck on an old page.
    @GestureState private var dragged: Int? = nil

    private static let tile = CGSize(width: 112, height: 168)

    init(reader: ReaderModel) { _reader = ObservedObject(wrappedValue: reader) }

    private var count: Int { reader.pages.count }
    private var shown: Int { dragged ?? reader.currentPage }
    private var isReversed: Bool { reader.direction == .rightToLeft }
    /// Manga runs the other way, and so does its strip.
    private var numbers: [Int] { isReversed ? (1...max(1, count)).reversed() : Array(1...max(1, count)) }

    var body: some View {
        VStack(spacing: 6) {
            strip
            if count > 1 { bar.padding(.horizontal, 20) }
            HStack {
                Spacer()
                Text("Page \(shown.formatted()) of \(count.formatted())").font(.subheadline.monospacedDigit())
            }
            .padding(.horizontal, 20)
        }
        .padding(.top, 14)
        .padding(.bottom, 10)
        .foregroundStyle(theme.isDark ? Color.white : Color.black)
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22)
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()
        }
    }

    private var strip: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .bottom, spacing: 16) {
                    ForEach(numbers, id: \.self) { number in
                        Button { reader.jump(toPage: number) } label: {
                            PreviewTile(book: reader.book, number: number, images: reader.images, size: Self.tile,
                                        isLarge: number == shown, isOpen: reader.isOpen(number))
                        }
                        .buttonStyle(.plain)
                        .id(number)
                    }
                }
                .padding(.horizontal, 20)
                // Room above for the large one.
                .frame(height: Self.tile.height * PreviewTile.growth + 24, alignment: .bottom)
            }
            .frame(height: Self.tile.height * PreviewTile.growth + 24)
            .onAppear { scroll.scrollTo(shown, anchor: .center) }
            .task { scroll.scrollTo(shown, anchor: .center) }
            .onChange(of: shown) { _, page in
                if dragged == nil {
                    withAnimation(.easeOut(duration: 0.2)) { scroll.scrollTo(page, anchor: .center) }
                } else {
                    scroll.scrollTo(page, anchor: .center)
                }
            }
        }
    }

    private var bar: some View {
        GeometryReader { area in
            let done = count > 1 ? CGFloat(shown - 1) / CGFloat(count - 1) : 1
            ZStack(alignment: isReversed ? .trailing : .leading) {
                Capsule().fill(Color.primary.opacity(0.25))
                Capsule().fill(Color.primary).frame(width: max(6, area.size.width * done))
            }
            .frame(height: dragged == nil ? 5 : 9)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($dragged) { drag, page, _ in page = self.page(at: drag.location.x, of: area.size.width) }
                    .onEnded { reader.jump(toPage: page(at: $0.location.x, of: area.size.width)) }
            )
        }
        .frame(height: 34)
        .accessibilityElement()
        .accessibilityLabel("Page")
        .accessibilityValue("\(shown) of \(count)")
        .accessibilityAdjustableAction { reader.jump(toPage: min(count, max(1, reader.currentPage + ($0 == .increment ? 1 : -1)))) }
    }

    private func page(at x: CGFloat, of width: CGFloat) -> Int {
        let part = min(1, max(0, x / max(1, width)))
        return 1 + Int(((isReversed ? 1 - part : part) * CGFloat(count - 1)).rounded())
    }
}

struct PreviewTile: View {
    static let growth: CGFloat = 1.25

    let book: Book
    let number: Int
    let images: ImageLoader
    let size: CGSize
    let isLarge: Bool
    /// On screen right now, alone or as half of a pair.
    let isOpen: Bool
    @State private var image: UIImage?

    var body: some View {
        VStack(spacing: 5) {
            ZStack(alignment: .bottom) {
                Color.clear
                Group {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit()
                    } else {
                        Rectangle().fill(Color.primary.opacity(0.12)).overlay { ProgressView() }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay { if isOpen { RoundedRectangle(cornerRadius: 5).stroke(Color.primary, lineWidth: 2) } }
            }
            .frame(width: size.width, height: size.height)
            // Grows upward without moving its neighbours.
            .scaleEffect(isLarge ? Self.growth : 1, anchor: .bottom)
            Text("\(number)")
                .font(.caption.monospacedDigit())
                .fontWeight(isOpen ? .bold : .regular)
                .opacity(isOpen ? 1 : 0.7)
        }
        .contentShape(Rectangle())
        .zIndex(isLarge ? 1 : 0)
        .task(id: "\(book.id) \(number)") {
            let loaded = await images.preview(book: book, number: number)
            if !Task.isCancelled { image = loaded }
        }
        .accessibilityLabel("Page \(number)")
    }
}
