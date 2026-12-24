import SwiftUI

struct SetupView: View {
    enum Login: String, CaseIterable { case apiKey = "API key", password = "Email and password" }

    @EnvironmentObject private var model: AppModel
    @Environment(\.theme) private var theme
    @State private var home = ""
    @State private var away = ""
    @State private var login = Login.apiKey
    @State private var key = ""
    @State private var user = ""
    @State private var password = ""
    @State private var error: String?
    @State private var working = false
    @AppStorage("libraryMode") private var mode = LibraryMode.komga

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    addressField("192.168.0.10:25600", text: $home)
                } header: {
                    Text("Komga address")
                } footer: {
                    Text("The address you use at home. Without a port, 25600 is assumed.")
                }
                Section {
                    addressField("100.x.y.z:25600", text: $away)
                } header: {
                    Text("Tailscale address (optional)")
                } footer: {
                    Text("Used automatically when the home address doesn't answer.")
                }
                Section {
                    Picker("Sign in with", selection: $login) {
                        ForEach(Login.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if login == .apiKey {
                        SecureField("API key", text: $key)
                    } else {
                        TextField("Email", text: $user)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Password", text: $password)
                    }
                } footer: {
                    if login == .apiKey {
                        Text("Create one in Komga's web page: your account, then API Keys. You can revoke it there at any time.")
                    }
                }
                Section {
                    Button(action: connect) {
                        HStack {
                            Text(working ? "Connecting…" : "Connect")
                            Spacer()
                            if working { ProgressView() }
                        }
                    }
                    .disabled(working || !isComplete)
                    if let error {
                        Text(error).foregroundStyle(.red)
                    }
                }
                Section {
                    Button("Read local comics instead") { mode = .local }
                } footer: {
                    Text("Comics stored on this iPad are under Local at the top. You can connect to Komga any time.")
                }
            }
            .scrollContentBackground(.hidden)
            .background { Backdrop() }
            .navigationTitle("Riot Reader")
        }
    }

    private func addressField(_ prompt: String, text: Binding<String>) -> some View {
        TextField(prompt, text: text)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    private var isComplete: Bool {
        !home.isEmpty && (login == .apiKey ? !key.isEmpty : !user.isEmpty && !password.isEmpty)
    }

    private func connect() {
        guard let homeURL = ServerConfig.parse(home) else {
            error = "That Komga address doesn't look right."
            return
        }
        let awayURL = ServerConfig.parse(away)
        if !away.isEmpty && awayURL == nil {
            error = "That Tailscale address doesn't look right."
            return
        }
        let credentials: Credentials = login == .apiKey
            ? .apiKey(key.trimmingCharacters(in: .whitespacesAndNewlines))
            : .password(user: user.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
        working = true
        error = nil
        Task {
            do {
                try await model.signIn(ServerConfig(home: homeURL, away: awayURL, credentials: credentials))
            } catch {
                self.error = error.localizedDescription
            }
            working = false
        }
    }
}
