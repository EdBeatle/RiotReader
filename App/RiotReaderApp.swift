import SwiftUI

@main
struct RiotReaderApp: App {
    @StateObject private var model: AppModel
    @StateObject private var cloud: CloudModel
    @StateObject private var settings = ReaderSettings()
    @StateObject private var shelves = Shelves()
    @StateObject private var releases: ReleaseModel
    @StateObject private var tracked: TrackedModel
    @StateObject private var anilist: AniListModel
    @StateObject private var selection = Selection()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let model = AppModel(), releases = ReleaseModel()
        _model = StateObject(wrappedValue: model)
        _cloud = StateObject(wrappedValue: CloudModel(app: model))
        _anilist = StateObject(wrappedValue: AniListModel(app: model))
        _releases = StateObject(wrappedValue: releases)
        _tracked = StateObject(wrappedValue: TrackedModel(app: model, releases: releases))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(cloud)
                .environmentObject(settings)
                .environmentObject(shelves)
                .environmentObject(releases)
                .environmentObject(tracked)
                .environmentObject(selection)
                .environmentObject(anilist)
                .environment(\.theme, settings.themeName.theme)
                .preferredColorScheme(settings.themeName.theme.isDark ? .dark : .light)
                .tint(settings.themeName.theme.accent)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.flushInBackground() }
            if phase == .active {
                model.becameActive()
                cloud.becameActive()
                Task { await anilist.push() }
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
