import SwiftUI

@main
struct RiotReaderApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var settings = ReaderSettings()
    @StateObject private var shelves = Shelves()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(settings)
                .environmentObject(shelves)
                .environment(\.theme, settings.themeName.theme)
                .preferredColorScheme(settings.themeName.theme.isDark ? .dark : .light)
                .tint(settings.themeName.theme.accent)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.flushInBackground() }
            if phase == .active { model.becameActive() }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("withoutKomga") private var withoutKomga = false

    var body: some View {
        Group {
            if model.config == nil && !withoutKomga {
                SetupView()
            } else {
                MainView()
            }
        }
        .fullScreenCover(item: $model.openBook) { book in
            ReaderView(book: book, app: model)
        }
    }
}
