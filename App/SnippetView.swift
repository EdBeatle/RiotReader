import Photos
import SwiftUI
import UIKit

/// Saves the page on screen, or a panel dragged out on it, to Photos.
struct SnippetView: View {
    let book: Book
    /// Page numbers as they appear on screen, left to right.
    let pages: [Int]
    let images: ImageLoader
    let close: () -> Void

    @Environment(\.theme) private var theme
    @State private var picture: UIImage?
    /// Each page's share of the picture, from 0 to 1.
    @State private var parts: [ClosedRange<CGFloat>] = []
    @State private var box: CropBox?
    @State private var isDragging = false
    @State private var saving = false
    @State private var message: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 14) {
                Text(message ?? "Drag around a panel, or save the whole page.")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding(.top, 12)
                    .padding(.horizontal, 20)
                GeometryReader { area in canvas(area.size) }
                controls
            }
        }
        .task { await load() }
    }

    @ViewBuilder private func canvas(_ size: CGSize) -> some View {
        if let picture {
            let frame = Self.fitted(picture.size, in: size)
            ZStack(alignment: .topLeading) {
                Image(uiImage: picture).resizable()
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                if let box, !box.isEverything {
                    Path { path in
                        path.addRect(frame)
                        path.addRect(box.rect)
                    }
                    .fill(Color.black.opacity(0.6), style: FillStyle(eoFill: true))
                    Path { $0.addRect(box.rect) }.stroke(theme.accent, lineWidth: 2)
                    ForEach(0..<4, id: \.self) { corner in
                        Circle().fill(theme.accent).frame(width: 16, height: 16)
                            .offset(x: (corner % 2 == 0 ? box.rect.minX : box.rect.maxX) - 8,
                                    y: (corner < 2 ? box.rect.minY : box.rect.maxY) - 8)
                    }
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { drag in
                        message = nil
                        if !isDragging {
                            isDragging = true
                            box?.begin(at: drag.startLocation)
                        }
                        box?.drag(to: drag.location)
                    }
                    .onEnded { _ in
                        isDragging = false
                        box?.end()
                    }
            )
            .onChange(of: frame, initial: true) { _, new in box = CropBox(area: new) }
            .accessibilityLabel("Page preview")
        } else if message == nil {
            ProgressView().tint(.white).frame(width: size.width, height: size.height)
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Button("Close", action: close).buttonStyle(.bordered)
            Spacer()
            if parts.count == 2 {
                Button("Left page") { select(0) }.buttonStyle(.bordered)
                Button("Right page") { select(1) }.buttonStyle(.bordered)
            }
            if let box, !box.isEverything {
                Button(parts.count == 2 ? "Both pages" : "Whole page") { self.box = CropBox(area: box.area) }.buttonStyle(.bordered)
            }
            Spacer()
            Button { Task { await save() } } label: {
                Label(saving ? "Saving…" : "Save to Photos", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.borderedProminent)
            .disabled(saving || box == nil)
        }
        .tint(theme.accent)
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
    }

    private static func fitted(_ image: CGSize, in area: CGSize) -> CGRect {
        guard image.width > 0, image.height > 0, area.width > 0, area.height > 0 else { return .zero }
        let scale = min((area.width - 40) / image.width, area.height / image.height)
        let size = CGSize(width: image.width * scale, height: image.height * scale)
        return CGRect(x: (area.width - size.width) / 2, y: (area.height - size.height) / 2, width: size.width, height: size.height)
    }

    private func pageRect(_ index: Int, in area: CGRect) -> CGRect {
        let part = parts[index]
        return CGRect(x: area.minX + area.width * part.lowerBound, y: area.minY,
                      width: area.width * (part.upperBound - part.lowerBound), height: area.height)
    }

    private func select(_ index: Int) {
        guard let area = box?.area else { return }
        message = nil
        box?.select(pageRect(index, in: area))
    }

    private func load() async {
        do {
            var loaded: [UIImage] = []
            for page in pages { loaded.append(try await images.fullPage(book: book, number: page)) }
            let height = loaded.map(\.size.height).max() ?? 0
            let widths = loaded.map { $0.size.width * height / max(1, $0.size.height) }
            let total = widths.reduce(0, +)
            guard total > 0 else { return }
            var x: CGFloat = 0
            var ranges: [ClosedRange<CGFloat>] = []
            for width in widths {
                ranges.append((x / total)...((x + width) / total))
                x += width
            }
            parts = ranges
            picture = loaded.count == 1 ? loaded[0] : Self.joined(loaded, widths: widths, height: height)
        } catch {
            message = error.localizedDescription
        }
    }

    private static func joined(_ pages: [UIImage], widths: [CGFloat], height: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: widths.reduce(0, +).rounded(), height: height)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            var x: CGFloat = 0
            for (page, width) in zip(pages, widths) {
                page.draw(in: CGRect(x: x, y: 0, width: width, height: height))
                x += width
            }
        }
    }

    private func save() async {
        guard let picture, let box else { return }
        saving = true
        defer { saving = false }
        do {
            // A whole page is saved as the original file where Photos can take it.
            let whole = pages.indices.first { index in
                let page = pageRect(index, in: box.area)
                return abs(page.minX - box.rect.minX) < 1 && abs(page.width - box.rect.width) < 1 && abs(page.height - box.rect.height) < 1
            }
            let data: Data?
            if let whole {
                data = try await images.photoData(book: book, number: pages[whole])
            } else {
                let pixels = box.pixels(in: picture.size)
                data = picture.cgImage?.cropping(to: pixels).flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.95) }
            }
            guard let data else { throw PhotoSaver.Failure.noImage }
            try await PhotoSaver.save(data)
            message = "Saved to Photos"
        } catch {
            message = error.localizedDescription
        }
    }
}

enum PhotoSaver {
    enum Failure: LocalizedError {
        case denied, noImage

        var errorDescription: String? {
            switch self {
            case .denied: return "Photos access is off. Turn it on in Settings, under Apps. If you use LiveContainer, look for LiveContainer there."
            case .noImage: return "That part of the page couldn't be saved. Try a different selection."
            }
        }
    }

    static func save(_ data: Data) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw Failure.denied }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
        }
    }
}
