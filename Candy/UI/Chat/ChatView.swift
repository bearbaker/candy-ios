import SwiftUI

struct ChatView: View {
    @State private var model: ChatModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppContainer.self) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var atBottom = true
    @State private var doneSeconds: Int?
    @State private var workStartedAt = Date()
    @State private var zoomed: ZoomedImage?
    @State private var showingMacros = false

    init(sessionId: String, app: AppContainer) {
        let owner = "\(app.settings.serverUrl)|\(sessionId)"
        let settings = app.settings
        _model = State(initialValue: ChatModel(
            repository: app.repository,
            sessionId: sessionId,
            voice: app.voice,
            voiceOwner: owner,
            initialDraft: settings.readDraft(owner),
            saveDraft: { settings.writeDraft(owner, $0) }
        ))
    }

    var body: some View {
        VStack(spacing: 0) {
            if let request = model.permissions.first {
                PermissionCard(request: request) { model.replyPermission($0, $1) }
            } else if let question = model.questions.first {
                QuestionCard(
                    question: question,
                    onAnswer: { await model.answerQuestion(question.id, $0) },
                    onDismiss: { await model.dismissQuestion(question.id) }
                )
                .id(question.id)
            }
            if let error = model.sendError ?? model.error {
                ErrorBanner(message: error)
            }
            ZStack(alignment: .bottom) {
                messageList
                if let doneSeconds {
                    DonePill(seconds: doneSeconds)
                        .padding(.bottom, 16)
                        .transition(.scale(scale: 0.85).combined(with: .opacity).combined(with: .move(edge: .bottom)))
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if model.offline {
                    OfflineBanner(
                        title: "Lost connection to your PC",
                        subtitle: "Your draft is kept. Retrying…",
                        onRetry: { model.refresh() }
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                Composer(model: model)
            }
            .background(Palette.background)
            .animation(.easeInOut(duration: 0.25), value: model.offline)
        }
        .background(Palette.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .toolbar(model.call == nil ? .visible : .hidden, for: .navigationBar)
        .overlay {
            if let call = model.call {
                CallView(call: call, voice: model.voice, onEnd: { model.endCall() })
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.call == nil)
        .fullScreenCover(item: $zoomed) { ZoomView(image: $0.image) }
        .sheet(isPresented: $showingMacros) { MacrosSheet(model: model) }
        .onAppear {
            model.start()
            container.lastChatId = model.sessionId
            startPendingCall()
        }
        .onChange(of: container.pendingCall) { startPendingCall() }
        .onDisappear { model.stop() }
        .onChange(of: model.voice.results[model.voiceOwner]?.id) { model.claimVoiceResult() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                model.voice.stop(owner: model.voiceOwner)
                // A call running as a system call (CallKit) keeps going when the phone is locked;
                // without it iOS blocks the microphone in the background.
                if !(model.call?.inSystemCall ?? false) { model.endCall() }
            }
        }
        .onChange(of: model.working) { was, now in
            if now && !was {
                workStartedAt = Date()
            } else if was && !now && model.error == nil {
                // A small reward when the agent finishes a turn.
                let seconds = Int(Date().timeIntervalSince(workStartedAt))
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                withAnimation(.spring(duration: 0.3)) { doneSeconds = seconds }
                Task {
                    try? await Task.sleep(nanoseconds: 2_800_000_000)
                    withAnimation(.easeOut(duration: 0.2)) { doneSeconds = nil }
                }
            }
        }
    }

    /// Siri, Shortcuts or Recents asked for a call in this chat.
    private func startPendingCall() {
        guard let pending = container.pendingCall, pending.sessionId == model.sessionId else { return }
        container.pendingCall = nil
        if let moving = container.callHandoff {
            // A call switching chats: carry it on here.
            container.callHandoff = nil
            model.adoptCall(moving)
        } else if model.call == nil {
            model.startCall(askChat: pending.askChat)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 0) {
                Text(model.session?.title ?? "Session").font(CandyFont.titleSmall).lineLimit(1)
                if let dir = model.session?.directory {
                    Text(ProjectPaths.folderName(dir)).font(CandyFont.labelSmall)
                        .foregroundStyle(Palette.onSurfaceVariant).lineLimit(1)
                }
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if model.working {
                Button { model.interrupt() } label: { Image(systemName: "stop.circle") }
                    .accessibilityLabel("Interrupt")
            }
            Button { model.startCall() } label: { Image(systemName: "phone") }
                .accessibilityLabel("Call Candy")
                .disabled(model.sending)
            Button { atBottom = true; showingMacros = true } label: { Image(systemName: "play.rectangle") }
                .accessibilityLabel("Run a macro")
            Menu {
                Button { atBottom = true; model.requestScreenshot(.app) } label: {
                    Label("Screenshot the app", systemImage: "iphone")
                }
                Button { atBottom = true; model.requestScreenshot(.screen) } label: {
                    Label("Screenshot my PC screen", systemImage: "desktopcomputer")
                }
                Divider()
                Button { model.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            } label: {
                Image(systemName: "camera")
            }
            .accessibilityLabel("Ask for a screenshot")
            .disabled(model.sending)
        }
    }

    private var itemCount: Int {
        model.messages.count + model.localShots.count + model.macroRuns.count + (model.working ? 1 : 0)
    }

    /// Messages with directly taken screenshots and macro runs slotted in by time.
    private var timeline: [TimelineItem] {
        var items = model.messages.map(TimelineItem.message)
        let local: [(created: Millis, item: TimelineItem)] = model.localShots.map { (created: $0.created, item: TimelineItem.shot($0)) }
            + model.macroRuns.map { (created: $0.created, item: TimelineItem.macro($0)) }
        for entry in local.sorted(by: { $0.created < $1.created }) {
            let after = items.lastIndex { item in
                if case .message(let message) = item { return message.created <= entry.created }
                return true
            }
            items.insert(entry.item, at: after.map { $0 + 1 } ?? 0)
        }
        return items
    }

    @ViewBuilder
    private var messageList: some View {
        if model.loading && model.messages.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.messages.isEmpty && !model.working {
            EmptyState(title: "What would you like to build?",
                       subtitle: "Type a request below, or tap the microphone to dictate. You can review your words before sending.")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(timeline) { item in
                            switch item {
                            case .message(let message):
                                MessageItem(message: message, loadShot: model.screenshot, onZoom: { zoomed = ZoomedImage(image: $0) })
                                    .id(message.id)
                            case .shot(let shot):
                                LocalShotCard(shot: shot, load: model.screenshot,
                                              onZoom: { zoomed = ZoomedImage(image: $0) },
                                              onRetry: { model.retryShot(shot) },
                                              onAskAgent: { model.askAgentInstead(shot) })
                                    .id(shot.id)
                            case .macro(let run):
                                MacroRunCard(item: run, load: model.screenshot,
                                             onZoom: { zoomed = ZoomedImage(image: $0) },
                                             onRetry: { model.retryMacro(run) })
                                    .id(run.id)
                            }
                        }
                        if model.working { WorkingIndicator().id("working") }
                        Color.clear.frame(height: 1).id("bottom")
                            .onAppear { atBottom = true }
                            .onDisappear { atBottom = false }
                    }
                    .padding(16)
                }
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                .refreshable { model.refresh() }
                .onChange(of: itemCount) {
                    if atBottom { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) } }
                }
                .onChange(of: model.messages.last?.text.count) {
                    // A growing reply stays pinned to the bottom while you're following it.
                    if atBottom { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !atBottom {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(width: 42, height: 42)
                                .background(Palette.containerHighest, in: Circle())
                                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                        }
                        .foregroundStyle(Palette.onBackground)
                        .padding(16)
                        .accessibilityLabel("Jump to latest")
                        .transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(.easeOut(duration: 0.15), value: atBottom)
            }
        }
    }
}

private enum TimelineItem: Identifiable {
    case message(ChatMessage)
    case shot(LocalShot)
    case macro(MacroRunItem)

    var id: String {
        switch self {
        case .message(let message): return message.id
        case .shot(let shot): return shot.id
        case .macro(let run): return run.id
        }
    }
}

struct ZoomedImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// A screenshot from the PC, full screen. Pinch to zoom, drag to pan, double-tap to reset.
struct ZoomView: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .scaleEffect(scale)
                .offset(offset)
                .gesture(
                    MagnifyGesture()
                        .onChanged { scale = min(max(baseScale * $0.magnification, 1), 6) }
                        .onEnded { _ in baseScale = scale; if scale == 1 { offset = .zero; baseOffset = .zero } }
                        .simultaneously(with: DragGesture()
                            .onChanged { v in
                                guard scale > 1 else { return }
                                offset = CGSize(width: baseOffset.width + v.translation.width, height: baseOffset.height + v.translation.height)
                            }
                            .onEnded { _ in baseOffset = offset })
                )
                .onTapGesture(count: 2) {
                    withAnimation { scale = 1; baseScale = 1; offset = .zero; baseOffset = .zero }
                }
                .accessibilityLabel("Screenshot from your PC, zoomed")
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 44, height: 44).background(.white.opacity(0.15), in: Circle())
            }
            .padding(16)
            .accessibilityLabel("Close")
        }
    }
}
