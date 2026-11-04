import SwiftUI

@main
struct CandyApp: App {
    @State private var container = AppContainer()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(container)
                .tint(Palette.primary)
                .font(CandyFont.body)
        }
    }
}

enum Route: Hashable {
    case chat(String)
    case settings
}

/// Setup until a server (or the demo) is configured, then the session list.
struct RootView: View {
    @Environment(AppContainer.self) private var app
    @State private var path: [Route] = []

    var body: some View {
        Group {
            if app.settings.isConfigured && !app.pairing {
                NavigationStack(path: $path) {
                    SessionsView(openChat: { path.append(.chat($0)) },
                                 openSettings: { path.append(.settings) },
                                 pairAgain: { app.pairing = true })
                        .navigationDestination(for: Route.self) { route in
                            switch route {
                            case .chat(let id): ChatView(sessionId: id, app: app)
                            case .settings: SettingsView()
                            }
                        }
                }
                .transition(.opacity)
            } else {
                SetupView()
                    .transition(.opacity)
                    .onAppear { path = [] }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: app.settings.isConfigured && !app.pairing)
        .background(Palette.background.ignoresSafeArea())
        .task {
            // App Store screenshots only (see ScreenshotMode).
            guard ScreenshotMode.screen != nil else { return }
            let route = ScreenshotMode.prepare(app)
            try? await Task.sleep(nanoseconds: 600_000_000)
            path = route
        }
    }
}
