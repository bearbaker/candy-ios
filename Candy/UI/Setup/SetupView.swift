import SwiftUI

@MainActor
@Observable
final class SetupModel {
    var serverUrl: String
    var pairingInput = ""
    var token: String
    private(set) var busy = false
    var error: String?
    private(set) var info: ServerInfo?

    private let repository: OpenCodeRepository
    private let settings: SettingsStore
    private let onConnected: () -> Void

    init(repository: OpenCodeRepository, settings: SettingsStore, onConnected: @escaping () -> Void) {
        self.repository = repository
        self.settings = settings
        self.onConnected = onConnected
        serverUrl = settings.serverUrl == DemoData.url ? "" : settings.serverUrl
        token = settings.token
    }

    var canConnect: Bool { !busy && (serverUrl.nonBlank != nil || pairingInput.nonBlank != nil) }

    /// A scanned QR code connects straight away; there is nothing left to type.
    func scanned(_ value: String) {
        pairingInput = value
        connect()
    }

    /// Opens the app with sample data, no computer needed (also what app reviewers use).
    func startDemo() {
        repository.startDemo()
        onConnected()
    }

    func connect() {
        guard !busy else { return }
        busy = true
        error = nil
        let pairing = pairingInput
        let address = serverUrl
        let password = token
        Task {
            defer { busy = false }
            do {
                let target = Pairing.parse(pairing, fallbackBaseUrl: address)
                // A QR code can list several addresses (Wi-Fi, VPN, …). The code works only
                // once, so find one this phone can reach before redeeming it.
                let base: String
                if target.candidates.count > 1 {
                    guard let reachable = await repository.firstReachable(target.candidates) else {
                        throw CandyError("Couldn't reach your computer at \(target.candidates.joined(separator: ", ")). " +
                                         "Make sure the phone is on the same Wi-Fi, and that OpenCode accepts other devices " +
                                         "(run: opencode service set hostname 0.0.0.0).")
                    }
                    base = reachable
                } else {
                    base = target.baseUrl.nonBlank ?? address.trimmed()
                }
                guard base.nonBlank != nil else { throw CandyError("Enter a server address or paste a pairing link.") }

                let secret: String
                if let code = target.code {
                    secret = try await repository.redeemPairingCode(base, code: code)
                } else {
                    secret = password.trimmed()
                }
                let info = try await repository.testConnection(base, token: secret)
                self.info = info
                serverUrl = base
                token = secret
                settings.setToken(secret)
                settings.setServerUrl(base) // switches the app to the session list
                onConnected()
            } catch {
                self.error = Errors.friendly(error)
            }
        }
    }
}

struct SetupView: View {
    @Environment(AppContainer.self) private var app
    @State private var model: SetupModel?
    @State private var manualEntry = false
    @State private var showPassword = false
    @State private var scanning = false

    var body: some View {
        NavigationStack {
            Group {
                if let model { content(model) } else { Color.clear }
            }
            .background(Palette.background.ignoresSafeArea())
            .navigationTitle("Connect")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if app.pairing {
                    // Opened from "Pair again": the old connection still works, so allow going back.
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Cancel") { app.pairing = false }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Try demo") { model?.startDemo() }.disabled(model?.busy ?? true)
                }
            }
        }
        .onAppear {
            if model == nil {
                let app = self.app
                let m = SetupModel(repository: app.repository, settings: app.settings, onConnected: { app.pairing = false })
                manualEntry = m.serverUrl.nonBlank != nil
                model = m
            }
        }
    }

    @ViewBuilder
    private func content(_ model: SetupModel) -> some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    CandyLogo(size: 44)
                    Text("Connect your computer").font(CandyFont.headline)
                }
                Text("Open OpenCode on your computer and run `opencode pair`. Scan the QR code or paste its pairing link below.")
                    .font(CandyFont.bodyMedium)
                    .foregroundStyle(Palette.onSurfaceVariant)

                field("Pairing link or code") {
                    TextField("http://host/auth/connect/AB12CD", text: $model.pairingInput, axis: .vertical)
                        .lineLimit(2...4)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                .disabled(model.busy)

                Button {
                    scanning = true
                } label: {
                    Label("Scan QR code", systemImage: "qrcode.viewfinder")
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(model.busy)

                Button(manualEntry ? "Hide manual connection" : "Use a server address instead") {
                    withAnimation { manualEntry.toggle() }
                }
                .font(CandyFont.label)
                .disabled(model.busy)

                if manualEntry {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("For a short pairing code, also enter your server address.").font(CandyFont.bodySmall)
                        field("Server address") {
                            TextField("http://192.168.1.5:49374", text: $model.serverUrl)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        field("Password or token (optional)") {
                            HStack {
                                Group {
                                    if showPassword { TextField("", text: $model.token) } else { SecureField("", text: $model.token) }
                                }
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                Button(showPassword ? "Hide" : "Show") { showPassword.toggle() }.font(CandyFont.labelSmall)
                            }
                        }
                    }
                    .disabled(model.busy)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                Button {
                    model.connect()
                } label: {
                    if model.busy { ProgressView().tint(Palette.onPrimary) } else { Text("Connect") }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(!model.canConnect)

                // A way in without a computer: for curious people and for App Store reviewers.
                VStack(alignment: .leading, spacing: 8) {
                    Text("No computer handy?").font(CandyFont.titleSmall)
                    Text("Explore Candy with sample sessions. Nothing connects to a computer.")
                        .font(CandyFont.bodySmall).foregroundStyle(Palette.onSurfaceVariant)
                    Button { model.startDemo() } label: { Label("Try demo", systemImage: "play.fill") }
                        .buttonStyle(SecondaryButtonStyle())
                        .disabled(model.busy)
                }
                .padding(16)
                .background(Palette.containerHigh, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                if let error = model.error {
                    ErrorBanner(message: error).clipShape(RoundedRectangle(cornerRadius: 12))
                }
                if let info = model.info {
                    Text("Connected to OpenCode \(info.version)").font(CandyFont.bodySmall).foregroundStyle(Palette.primary)
                }

                Text("Same Wi-Fi: run `opencode service set hostname 0.0.0.0` then `opencode pair`.\nAnywhere: run `opencode pair --remote` for an internet link, or use Tailscale.")
                    .font(CandyFont.bodySmall)
                    .foregroundStyle(Palette.onSurfaceVariant)
                    .padding(.top, 8)

                Text("Candy is an unofficial app and isn't made by the OpenCode team.")
                    .font(CandyFont.labelSmall)
                    .foregroundStyle(Palette.onSurfaceVariant)
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $scanning) {
            QRScannerSheet { code in
                scanning = false
                model.scanned(code)
            }
        }
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(CandyFont.labelSmall).foregroundStyle(Palette.onSurfaceVariant)
            content()
                .font(CandyFont.body)
                .padding(.horizontal, 14).padding(.vertical, 12)
                .background(Palette.containerLowest, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Palette.outline, lineWidth: 1))
        }
    }
}
