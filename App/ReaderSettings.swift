import SwiftUI

enum FitMode: String, CaseIterable { case page, width, height
    var label: String {
        switch self {
        case .page: return "Whole page"
        case .width: return "Width"
        case .height: return "Height"
        }
    }
}

enum SpreadMode: String, CaseIterable { case automatic, always, never
    var label: String {
        switch self {
        case .automatic: return "In landscape"
        case .always: return "Always"
        case .never: return "Never"
        }
    }
}

enum Direction: String, CaseIterable { case leftToRight, rightToLeft, vertical
    var label: String {
        switch self {
        case .leftToRight: return "Left to right"
        case .rightToLeft: return "Right to left"
        case .vertical: return "Scroll"
        }
    }

    /// From the reading direction set on the series in Komga.
    init?(komga: String?) {
        switch komga {
        case "LEFT_TO_RIGHT": self = .leftToRight
        case "RIGHT_TO_LEFT": self = .rightToLeft
        case "VERTICAL", "WEBTOON": self = .vertical
        default: return nil
        }
    }
}

struct Adjustments: Equatable, Hashable {
    var brightness = 0.0
    var contrast = 1.0
    var whiteBalance = false
    var isNeutral: Bool { self == Adjustments() }
}

@MainActor
final class ReaderSettings: ObservableObject {
    @AppStorage("theme") var themeName = ThemeName.komgaDark
    @AppStorage("fit") var fit = FitMode.page
    @AppStorage("spreads") var spreads = SpreadMode.automatic
    @AppStorage("tapZones") var tapZones = true
    @AppStorage("animateTurns") var animateTurns = true
    @AppStorage("keepAwake") var keepAwake = true
    @AppStorage("brightness") var brightness = 0.0
    @AppStorage("contrast") var contrast = 1.0
    @AppStorage("whiteBalance") var whiteBalance = false

    var adjustments: Adjustments {
        Adjustments(brightness: brightness, contrast: contrast, whiteBalance: whiteBalance)
    }
}

/// Choices that belong to one series or book rather than to the whole app.
enum SavedChoices {
    /// Your own choice wins; otherwise the last direction Komga reported.
    static func direction(series: String) -> Direction {
        let saved = UserDefaults.standard
        return (saved.string(forKey: "direction-\(series)") ?? saved.string(forKey: "komga-direction-\(series)"))
            .flatMap(Direction.init(rawValue:)) ?? .leftToRight
    }
    static func setDirection(_ value: Direction, series: String) {
        UserDefaults.standard.set(value.rawValue, forKey: "direction-\(series)")
    }
    static func clearDirection(series: String) {
        UserDefaults.standard.removeObject(forKey: "direction-\(series)")
    }
    /// Remembered so that downloads open the right way round when offline.
    static func setKomgaDirection(_ value: String?, series: String) {
        UserDefaults.standard.set(Direction(komga: value)?.rawValue, forKey: "komga-direction-\(series)")
    }
    static func isShifted(book: String) -> Bool { UserDefaults.standard.bool(forKey: "shift-\(book)") }
    static func setShifted(_ value: Bool, book: String) {
        UserDefaults.standard.set(value, forKey: "shift-\(book)")
    }
}
