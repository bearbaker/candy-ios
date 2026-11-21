import SwiftUI

@MainActor
@Observable
final class SettingsModel {
    private(set) var agents: [AgentInfo] = []
    private(set) var models: [ModelInfo] = []
    private(set) var loading = false
    private(set) var error: String?
    private(set) var serverVersion: String?

    @ObservationIgnored private let repository: OpenCodeRepository
    @ObservationIgnored private let settings: SettingsStore

    init(repository: OpenCodeRepository, settings: SettingsStore) {
        self.repository = repository
        self.settings = settings
    }

    func load() {
        loading = true
        error = nil
        Task {
            do {
                let info = try await repository.testConnection(settings.serverUrl)
                agents = try await repository.agents()
                models = try await repository.models()
                serverVersion = info.version
            } catch {
                self.error = Errors.friendly(error)
            }
            loading = false
        }
    }
}

struct SettingsView: View {
    @Environment(AppContainer.self) private var app
    @State private var model: SettingsModel?
    @State private var confirmSignOut = false
    @State private var keyDraft = ""
    @State private var revealKey = false

    var body: some View {
        Form {
            Section("Computer") {
                LabeledContent("Server", value: app.repository.isDemo ? "Demo" : app.settings.serverUrl)
                if let version = model?.serverVersion {
                    LabeledContent("OpenCode", value: version)
                }
                if let error = model?.error {
                    Text(error).font(CandyFont.bodySmall).foregroundStyle(Palette.error)
                }
            }

            Section {
                Picker("Default agent", selection: Binding(get: { app.settings.agent }, set: { app.settings.setAgent($0) })) {
                    Text("Server default").tag("")
                    ForEach(model?.agents ?? []) { Text($0.name).tag($0.id) }
                }
                Picker("Default model", selection: Binding(get: { app.settings.model }, set: { app.settings.setModel($0) })) {
                    Text("Server default").tag("")
                    ForEach(model?.models ?? []) { Text($0.name).tag($0.ref) }
                }
            } header: {
                Text("New chats")
            } footer: {
                Text("Used when you start a chat from this phone.")
            }

            Section {
                Picker("Mode", selection: Binding(get: { app.voice.mode }, set: { app.voice.setMode($0) })) {
                    ForEach(VoiceMode.allCases) { mode in
                        VStack(alignment: .leading) {
                            Text(mode.label)
                            Text(mode.hint).font(CandyFont.bodySmall).foregroundStyle(Palette.onSurfaceVariant)
                        }
                        .tag(mode)
                    }
                }
                .pickerStyle(.navigationLink)

                if app.voice.mode.sarvam {
                    sarvamKeyRows
                    Picker("Hindi words in", selection: Binding(get: { app.voice.sarvamScript }, set: { app.voice.setSarvamScript($0) })) {
                        Text("हिंदी").tag(SarvamTranscript.scriptMixed)
                        Text("Roman").tag(SarvamTranscript.scriptRoman)
                    }
                    .pickerStyle(.segmented)
                }
            } header: {
                Text("Voice input")
            } footer: {
                Text(voiceFooter)
            }

            Section {
                Picker("Voice", selection: Binding(get: { app.voice.callVoice }, set: { app.voice.setCallVoice($0) })) {
                    ForEach(CallVoice.allCases) { voice in
                        VStack(alignment: .leading) {
                            Text(voice.label)
                            Text(voice.hint).font(CandyFont.bodySmall).foregroundStyle(Palette.onSurfaceVariant)
                        }
                        .tag(voice)
                    }
                }
                .pickerStyle(.navigationLink)
                Toggle("Interrupt by talking", isOn: Binding(get: { app.voice.talkOver }, set: { app.voice.setTalkOver($0) }))
                if app.voice.callVoice.sarvam && !app.voice.mode.sarvam {
                    sarvamKeyRows
                }
            } header: {
                Text("Call Candy")
            } footer: {
                Text(callFooter)
            }

            Section {
                Button(app.repository.isDemo ? "Exit demo" : "Disconnect", role: .destructive) { confirmSignOut = true }
            } footer: {
                Text("Candy is an unofficial app for OpenCode and isn't made by the OpenCode team. Your code stays on your computer.")
            }

            Section("About") {
                LabeledContent("Version", value: Self.appVersion)
                NavigationLink("Licenses") { LicensesView() }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Palette.background.ignoresSafeArea())
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { model?.load() }
        .onAppear {
            keyDraft = app.voice.sarvamKey
            if model == nil {
                let m = SettingsModel(repository: app.repository, settings: app.settings)
                model = m
                m.load()
            }
        }
        .alert(app.repository.isDemo ? "Exit demo?" : "Disconnect?", isPresented: $confirmSignOut) {
            Button(app.repository.isDemo ? "Exit demo" : "Disconnect", role: .destructive) { app.settings.signOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You'll need to pair again to reconnect this phone.")
        }
    }

    @ViewBuilder private var sarvamKeyRows: some View {
        HStack {
            Group {
                if revealKey { TextField("Your Sarvam API key (optional)", text: $keyDraft) }
                else { SecureField("Your Sarvam API key (optional)", text: $keyDraft) }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            Button(revealKey ? "Hide" : "Show") { revealKey.toggle() }.font(CandyFont.labelSmall)
        }
        Button("Save key") { app.voice.setSarvamKey(keyDraft) }
            .disabled(keyDraft.trimmed() == app.voice.sarvamKey)
    }

    private var callFooter: String {
        callVoiceFooter + (app.voice.talkOver
            ? " The mic stays on while Candy talks, so you can just start talking to interrupt it."
            : "")
    }

    private var callVoiceFooter: String {
        guard app.voice.callVoice.sarvam else { return "Replies are read with Apple's built-in voice." }
        if app.voice.sarvamKey.isEmpty {
            return "Free daily voice through Candy. Add your own Sarvam key (dashboard.sarvam.ai) for unlimited use. Falls back to Apple's voice if Sarvam isn't available."
        }
        return "Uses your Sarvam key, about ₹1 per 1,000 characters read aloud. Falls back to Apple's voice if Sarvam fails."
    }

    private var voiceFooter: String {
        if app.voice.mode.sarvam {
            return app.voice.sarvamKey.isEmpty
                ? "Free: 15 minutes a day through Candy's voice service. For unlimited use, add your own key from dashboard.sarvam.ai. It stays only on this phone."
                : "Your key is saved only on this phone. Audio goes to Sarvam only while you dictate."
        }
        if app.voice.mode.onDeviceOnly { return "Audio never leaves this iPhone." }
        return "Audio goes to Apple for transcription; only the text goes to your computer."
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

private struct LicensesView: View {
    var body: some View {
        List {
            Section("Plus Jakarta Sans") { Text(Self.text("PlusJakartaSans-OFL")).font(CandyFont.code) }
            Section("JetBrains Mono") { Text(Self.text("JetBrainsMono-OFL")).font(CandyFont.code) }
        }
        .navigationTitle("Licenses")
    }

    static func text(_ name: String) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "SIL Open Font License 1.1" }
        return text
    }
}
