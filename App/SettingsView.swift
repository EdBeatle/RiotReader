import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: ReaderSettings
    @State private var cacheSize: Int64 = 0
    @State private var address: String?
    @State private var confirming = false
    @AppStorage("libraryMode") private var mode = LibraryMode.komga

    var body: some View {
        Form {
            Section("Theme") {
                Picker("Theme", selection: $settings.themeName) {
                    ForEach(ThemeName.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Section("Reading") {
                Picker("Fit", selection: $settings.fit) { ForEach(FitMode.allCases, id: \.self) { Text($0.label).tag($0) } }
                Picker("Two pages", selection: $settings.spreads) { ForEach(SpreadMode.allCases, id: \.self) { Text($0.label).tag($0) } }
                Toggle("Tap the edges to turn pages", isOn: $settings.tapZones)
                Toggle("Taps show the rest of a tall or wide page first", isOn: $settings.scrollFirst)
                Toggle("Slide between pages", isOn: $settings.animateTurns)
                Toggle("Keep the screen on", isOn: $settings.keepAwake)
            }
            Section {
                Picker("Single pages", selection: $settings.autoSingle) { autoChoices }
                Picker("Wide pages and spreads", selection: $settings.autoWide) { autoChoices }
            } header: {
                Text("Automatic fit")
            } footer: {
                Text("What Fit does when it is set to Automatic. Whole page shows everything at once; Width and Height fill the screen in that direction.")
            }
            .disabled(settings.fit != .automatic)
            Section("Storage") {
                LabeledContent("Page cache", value: ByteCountFormatter.string(fromByteCount: cacheSize, countStyle: .file))
                Button("Clear page cache") {
                    Task {
                        await model.store.clearCache()
                        cacheSize = await model.store.cacheSize()
                    }
                }
            }
            Section("Komga") {
                if model.config == nil {
                    Button("Connect to Komga") { mode = .komga }
                } else {
                    LabeledContent("Connected to", value: address ?? "Not connected")
                    Button("Sign out", role: .destructive) { confirming = true }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("Settings")
        .confirmationDialog("Sign out of Komga?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { model.signOut() }
        } message: {
            Text("Downloads and local comics stay on this iPad.")
        }
        .task(id: model.refresh) {
            cacheSize = await model.store.cacheSize()
            address = await model.client?.activeAddress?.absoluteString
        }
    }

    private var autoChoices: some View {
        ForEach([FitMode.page, .width, .height], id: \.self) { Text($0.label).tag($0) }
    }
}
