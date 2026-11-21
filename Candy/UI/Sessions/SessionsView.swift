import AppIntents
import SwiftUI

/// Why the project list is open.
enum ProjectPicker: Identifiable, Equatable {
    /// "New chat" was tapped before any project was chosen.
    case forNewChat
    /// The project chip was tapped.
    case choose
    /// "Move to project…" on a session.
    case move(Session)

    var id: String {
        switch self {
        case .forNewChat: return "new"
        case .choose: return "choose"
        case .move(let s): return "move-" + s.id
        }
    }
}

@MainActor
@Observable
final class SessionsModel {
    private(set) var sessions: [Session] = []
    private(set) var loading = false
    private(set) var creating = false
    var error: String?
    private(set) var projects: [Project] = []
    private(set) var loadingProjects = false
    /// Where new chats are created. Nil until the user picks one.
    private(set) var project: Project?
    var picker: ProjectPicker?
    private(set) var query = ""
    /// The PC can't be reached: shows the fainted candy instead of a red error.
    private(set) var offline = false
    /// Seconds until the next automatic retry while offline.
    private(set) var retryIn: Int?

    func setQuery(_ value: String) {
        guard value != query else { return }
        query = value
        requestLoad(debounce: true)
    }

    @ObservationIgnored private let repository: OpenCodeRepository
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var pendingOnCreated: ((String) -> Void)?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var retryAttempt = 0
    /// Waits before each automatic retry while offline; the last one repeats.
    private static let retrySeconds = [5, 10, 20, 30]

    init(repository: OpenCodeRepository) {
        self.repository = repository
    }

    var isDemo: Bool { repository.isDemo }

    func startIfNeeded() {
        guard !started else { return }
        started = true
        refresh()
    }

    func refresh() {
        retryTask?.cancel()
        retryTask = nil
        retryIn = nil
        requestLoad(debounce: false)
        loadProjects()
    }

    /// Shows a failure: the offline state for an unreachable PC, a short message otherwise.
    private func fail(_ error: Error) {
        if Errors.isOffline(error) {
            offline = true
            self.error = nil
            scheduleRetry()
        } else {
            self.error = Errors.friendly(error)
        }
    }

    /// Retries on its own while offline: after 5, 10, 20, then every 30 seconds.
    private func scheduleRetry() {
        guard retryTask == nil else { return }
        let wait = Self.retrySeconds[min(retryAttempt, Self.retrySeconds.count - 1)]
        retryAttempt += 1
        retryTask = Task { [weak self] in
            for left in stride(from: wait, through: 1, by: -1) {
                self?.retryIn = left
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
            }
            guard let self else { return }
            self.retryTask = nil
            self.refresh()
        }
    }

    private func backOnline() {
        retryTask?.cancel()
        retryTask = nil
        retryAttempt = 0
        retryIn = nil
        offline = false
    }

    deinit {
        retryTask?.cancel()
    }

    func create(_ onCreated: @escaping (String) -> Void) {
        guard !creating else { return }
        guard let project else {
            // Ask once; after that new chats go straight to the chosen project.
            pendingOnCreated = onCreated
            openPicker(.forNewChat)
            return
        }
        createIn(project.directory, onCreated)
    }

    func openPicker(_ reason: ProjectPicker) {
        picker = reason
        loadProjects()
    }

    func dismissPicker() {
        pendingOnCreated = nil
        picker = nil
    }

    func pick(_ project: Project) {
        let reason = picker
        picker = nil
        switch reason {
        case .move(let session): move(session, to: project)
        case .forNewChat:
            remember(project)
            if let pending = pendingOnCreated { createIn(project.directory, pending) }
            pendingOnCreated = nil
        case .choose, .none:
            remember(project)
        }
    }

    func delete(_ id: String) {
        Task {
            do {
                try await repository.deleteSession(id)
                sessions.removeAll { $0.id == id }
            } catch {
                fail(error)
            }
        }
    }

    private func remember(_ project: Project) {
        repository.saveProjectDir(project.directory)
        self.project = project
    }

    private func move(_ session: Session, to project: Project) {
        guard !ProjectPaths.same(session.directory, project.directory) else { return }
        Task {
            do {
                try await repository.moveSession(session.id, directory: project.directory)
                refresh()
            } catch {
                fail(error)
            }
        }
    }

    private func loadProjects() {
        guard !loadingProjects else { return }
        loadingProjects = true
        Task {
            // Older servers have no project list; fall back to the folders sessions live in.
            let listed = (try? await repository.projects()) ?? []
            let list = listed.isEmpty ? Mappers.projectsFromSessions(sessions) : listed
            projects = list
            if project == nil { project = savedProject(list) }
            loadingProjects = false
        }
    }

    private func savedProject(_ projects: [Project]) -> Project? {
        guard let saved = repository.savedProjectDir.nonBlank else { return nil }
        return projects.first { ProjectPaths.same($0.directory, saved) }
            ?? Project(id: saved, directory: saved, name: ProjectPaths.folderName(saved), lastActive: 0)
    }

    private func createIn(_ directory: String, _ onCreated: @escaping (String) -> Void) {
        guard !creating else { return }
        creating = true
        error = nil
        Task {
            do {
                let session = try await repository.createSession(directory: directory)
                sessions.insert(session, at: 0)
                creating = false
                onCreated(session.id)
            } catch {
                creating = false
                fail(error)
            }
        }
    }

    private func requestLoad(debounce: Bool) {
        generation += 1
        let current = generation
        let query = self.query
        searchTask?.cancel()
        loading = true
        error = nil
        searchTask = Task {
            if debounce { try? await Task.sleep(nanoseconds: 250_000_000) }
            if Task.isCancelled { return }
            do {
                let result = try await repository.sessions(search: query)
                guard current == generation else { return }
                backOnline()
                sessions = result
                loading = false
                // Lets Siri know chat names for "Call Candy about …".
                CandyShortcuts.updateAppShortcutParameters()
                if projects.isEmpty { projects = Mappers.projectsFromSessions(result) }
                if project == nil { project = savedProject(projects) }
            } catch {
                guard current == generation, !(error is CancellationError) else { return }
                loading = false
                fail(error)
            }
        }
    }
}

struct SessionsView: View {
    let openChat: (String) -> Void
    let openSettings: () -> Void
    let pairAgain: () -> Void

    @Environment(AppContainer.self) private var app
    @State private var model: SessionsModel?
    @State private var pendingDelete: Session?

    var body: some View {
        Group {
            if let model { content(model) } else { Color.clear }
        }
        .background(Palette.background.ignoresSafeArea())
        .onAppear {
            if model == nil { model = SessionsModel(repository: app.repository) }
            model?.startIfNeeded()
        }
    }

    @ViewBuilder
    private func content(_ model: SessionsModel) -> some View {
        @Bindable var model = model
        Group {
            if model.offline && model.sessions.isEmpty {
                OfflineState(retryIn: model.retryIn, retrying: model.loading,
                             onRetry: { model.refresh() }, onPairAgain: pairAgain)
            } else {
                sessionList(model)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.offline && model.sessions.isEmpty)
        .searchable(text: Binding(get: { model.query }, set: { model.setQuery($0) }), prompt: "Search sessions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    CandyLogo(size: 26)
                    Text("Candy").font(CandyFont.title)
                    if model.isDemo {
                        Text("DEMO").font(CandyFont.labelSmall)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Candy.lemon, in: Capsule())
                            .foregroundStyle(Candy.plum)
                    }
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("Refresh")
                Button { openSettings() } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !(model.offline && model.sessions.isEmpty) {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    model.create(openChat)
                } label: {
                    HStack(spacing: 8) {
                        if model.creating { ProgressView().tint(Candy.plum) } else { Image(systemName: "plus") }
                        Text(model.creating ? "Creating…" : "New chat")
                    }
                    .font(CandyFont.label)
                    .foregroundStyle(Candy.plum)
                    .padding(.horizontal, 20).frame(height: 54)
                    .background(Candy.lemon, in: Capsule())
                    .shadow(color: Candy.plum.opacity(0.2), radius: 10, y: 4)
                }
                .disabled(model.creating)
                .padding(20)
            }
        }
        .sheet(item: $model.picker, onDismiss: { model.dismissPicker() }) { reason in
            ProjectPickerSheet(model: model, reason: reason)
                .presentationDetents([.medium, .large])
        }
        .alert("Delete session?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
               presenting: pendingDelete) { session in
            Button("Delete", role: .destructive) { model.delete(session.id) }
            Button("Cancel", role: .cancel) {}
        } message: { session in
            Text("“\(session.title)” will be removed from OpenCode. This can't be undone.")
        }
    }

    private func sessionList(_ model: SessionsModel) -> some View {
        List {
            Section {
                projectChip(model)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            }
            if model.offline {
                OfflineBanner(
                    title: "Your PC is offline",
                    subtitle: model.retryIn.map { "Retrying in \($0) s…" } ?? "Retrying…",
                    onRetry: { model.refresh() }
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                .transition(.opacity)
            }
            if let error = model.error {
                ErrorBanner(message: error)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if model.loading && model.sessions.isEmpty {
                SkeletonList().listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets())
            } else if model.sessions.isEmpty {
                EmptyState(
                    title: model.query.isEmpty ? "No sessions yet" : "No matches",
                    subtitle: model.query.isEmpty ? "Tap New chat to ask Candy to build something on your computer." : "Try a different search.",
                    systemImage: model.query.isEmpty ? "bubble.left.and.text.bubble.right" : "magnifyingglass"
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                ForEach(model.sessions) { session in
                    Button { openChat(session.id) } label: { SessionRow(session: session) }
                        // Faded while offline: the list is what we last saw, not live.
                        .opacity(model.offline ? 0.55 : 1)
                        .listRowBackground(Palette.background)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) { pendingDelete = session } label: { Label("Delete", systemImage: "trash") }
                            Button { model.openPicker(.move(session)) } label: { Label("Move", systemImage: "folder") }
                                .tint(Candy.grape)
                        }
                        .contextMenu {
                            Button { model.openPicker(.move(session)) } label: { Label("Move to project…", systemImage: "folder") }
                            Button(role: .destructive) { pendingDelete = session } label: { Label("Delete", systemImage: "trash") }
                        }
                }
            }
            Color.clear.frame(height: 72).listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { model.refresh() }
    }

    private func projectChip(_ model: SessionsModel) -> some View {
        Button { model.openPicker(.choose) } label: {
            HStack(spacing: 6) {
                Image(systemName: "folder").font(.system(size: 13))
                Text(model.project.map { "New chats go to \($0.name)" } ?? "Choose a project for new chats")
                    .lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
            }
            .font(CandyFont.label)
            .foregroundStyle(Palette.onSecondaryContainer)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Palette.secondaryContainer, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct SessionRow: View {
    let session: Session

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(session.title).font(CandyFont.titleSmall).foregroundStyle(Palette.onBackground).lineLimit(2)
            HStack(spacing: 6) {
                if let dir = session.directory {
                    Label(ProjectPaths.folderName(dir), systemImage: "folder").labelStyle(.titleAndIcon)
                }
                Text(TimeFormat.relative(session.updated))
                let cost = TimeFormat.cost(session.cost)
                if !cost.isEmpty { Text("· " + cost) }
            }
            .font(CandyFont.bodySmall)
            .foregroundStyle(Palette.onSurfaceVariant)
            .lineLimit(1)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

private struct ProjectPickerSheet: View {
    let model: SessionsModel
    let reason: ProjectPicker

    var body: some View {
        NavigationStack {
            Group {
                if model.loadingProjects && model.projects.isEmpty {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.projects.isEmpty {
                    EmptyState(title: "No projects yet",
                               subtitle: "Open a folder in OpenCode on your computer once, then it shows up here.",
                               systemImage: "folder")
                } else {
                    List(model.projects) { project in
                        Button { model.pick(project) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "folder.fill").foregroundStyle(Candy.grape)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(project.name).font(CandyFont.titleSmall).lineLimit(1)
                                    Text(project.directory).font(CandyFont.bodySmall).foregroundStyle(Palette.onSurfaceVariant)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                                if isSelected(project) {
                                    Image(systemName: "checkmark").foregroundStyle(Palette.primary).accessibilityLabel("Selected")
                                }
                            }
                        }
                        .foregroundStyle(Palette.onBackground)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.dismissPicker() } }
            }
        }
    }

    private var title: String {
        switch reason {
        case .forNewChat: return "Start the chat in…"
        case .choose: return "New chats go to…"
        case .move: return "Move to project"
        }
    }

    private func isSelected(_ project: Project) -> Bool {
        switch reason {
        case .move(let session): return ProjectPaths.same(session.directory, project.directory)
        default: return ProjectPaths.same(model.project?.directory, project.directory)
        }
    }
}
