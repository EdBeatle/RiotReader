import SwiftUI

@main
struct RiotReaderApp: App {
    @StateObject private var model: AppModel
    @StateObject private var cloud: CloudModel
    @StateObject private var settings = ReaderSettings()
    @StateObject private var shelves = Shelves()
    @StateObject private var releases = ReleaseModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let model = AppModel()
        _model = StateObject(wrappedValue: model)
        _cloud = StateObject(wrappedValue: CloudModel(app: model))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(cloud)
                .environmentObject(settings)
                .environmentObject(shelves)
                .environmentObject(releases)
                .environment(\.theme, settings.themeName.theme)
                .preferredColorScheme(settings.themeName.theme.isDark ? .dark : .light)
                .tint(settings.themeName.theme.accent)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.flushInBackground() }
            if phase == .active {
                model.becameActive()
                cloud.becameActive()
            }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        MainView()
        .fullScreenCover(item: $model.openBook) { book in
            ReaderView(book: book, app: model)
        }
    }
}
