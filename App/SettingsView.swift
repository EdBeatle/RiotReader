import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: ReaderSettings
    @State private var cacheSize: Int64 = 0
    @State private var address: String?
    @State private var confirming = false
    @AppStorage("withoutKomga") private var withoutKomga = false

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
                    Button("Connect to Komga") { withoutKomga = false }
                } else {
                    LabeledContent("Connected to", value: address ?? "Not connected")
                    Button("Sign out", role: .destructive) { confirming = true }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("Settings")
        .confirmationDialog("Sign out of Komga?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) {
                withoutKomga = false
                model.signOut()
            }
        } message: {
            Text("Downloads and local comics stay on this iPad.")
        }
        .task(id: model.refresh) {
            cacheSize = await model.store.cacheSize()
            address = await model.client?.activeAddress?.absoluteString
        }
    }
}
