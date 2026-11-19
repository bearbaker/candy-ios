import ImageIO
import SwiftUI

struct MessageItem: View {
    let message: ChatMessage
    let loadShot: (String) async throws -> Data
    let onZoom: (UIImage) -> Void

    var body: some View {
        switch message.role {
        case .user: UserBubble(text: message.text)
        case .assistant: AssistantMessage(message: message, loadShot: loadShot, onZoom: onZoom)
        case .system, .info:
            if !message.text.trimmed().isEmpty {
                Text(message.text).font(CandyFont.bodySmall).foregroundStyle(Palette.onSurfaceVariant)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct Bubble<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack {
            Spacer(minLength: 48)
            content
                .foregroundStyle(Palette.onPrimaryContainer)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(Palette.primaryContainer,
                            in: UnevenRoundedRectangle(topLeadingRadius: 22, bottomLeadingRadius: 22,
                                                       bottomTrailingRadius: 6, topTrailingRadius: 22, style: .continuous))
        }
    }
}

private struct UserBubble: View {
    let text: String

    var body: some View {
        if text.trimmed().isEmpty {
            EmptyView()
        } else if let kind = Screenshots.requestKind(text) {
            // The user's own screenshot request, shown compactly instead of the long agent prompt.
            Bubble {
                Label("Asked for a screenshot of \(kind.label)", systemImage: "camera").font(CandyFont.bodyMedium)
            }
        } else if let heard = CallScript.heardText(text) {
            Bubble {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "phone").font(.system(size: 13)).padding(.top, 3).accessibilityLabel("Said on a call")
                    Text(heard).font(CandyFont.body)
                }
            }
        } else {
            Bubble { Text(text).font(CandyFont.body).textSelection(.enabled) }
        }
    }
}

private struct AssistantMessage: View {
    let message: ChatMessage
    let loadShot: (String) async throws -> Data
    let onZoom: (UIImage) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            CandyLogo(size: 28)
            VStack(alignment: .leading, spacing: 10) {
                if let reasoning = message.reasoning { ReasoningBlock(text: reasoning) }
                if !message.text.trimmed().isEmpty { RichText(text: message.text) }
                ForEach(Screenshots.paths(in: message.text), id: \.self) { path in
                    ScreenshotCard(path: path, load: loadShot, onZoom: onZoom)
                }
                ForEach(Array(message.tools.enumerated()), id: \.offset) { ToolCard(tool: $0.element) }
                if let error = message.error {
                    ErrorBanner(message: error).clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Reply text with inline Markdown (bold, `code`, links) and fenced code blocks.
private struct RichText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.segments(text).enumerated()), id: \.offset) { _, segment in
                if segment.code {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(segment.text).font(CandyFont.code).textSelection(.enabled).padding(10)
                    }
                    .background(Palette.container, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else if !segment.text.trimmed().isEmpty {
                    Text(Self.markdown(segment.text.trimmingCharacters(in: .newlines)))
                        .font(CandyFont.body)
                        .foregroundStyle(Palette.onBackground)
                        .textSelection(.enabled)
                }
            }
        }
    }

    struct Segment { let text: String; let code: Bool }

    /// Splits on ``` fences; odd pieces are code (an unclosed fence, mid-stream, counts as code).
    static func segments(_ text: String) -> [Segment] {
        let parts = text.components(separatedBy: "```")
        return parts.enumerated().map { index, part in
            guard index % 2 == 1 else { return Segment(text: part, code: false) }
            var lines = part.components(separatedBy: "\n")
            // Drop the language tag on the opening line ("```swift").
            if let first = lines.first, !first.contains(" "), lines.count > 1 { lines.removeFirst() }
            return Segment(text: lines.joined(separator: "\n").trimmingCharacters(in: .newlines), code: true)
        }
    }

    static func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

private struct ReasoningBlock: View {
    let text: String
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(expanded ? "Hide reasoning" : "Show reasoning") {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
            }
            .font(CandyFont.label)
            if expanded {
                Text(text).font(CandyFont.bodySmall).foregroundStyle(Palette.onSurfaceVariant).textSelection(.enabled)
            }
        }
    }
}

struct ToolCard: View {
    let tool: ToolCall
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 13)).foregroundStyle(Palette.onSurfaceVariant)
                Text(tool.name).font(CandyFont.label)
                if let input = tool.input, !expanded {
                    Text(input).font(CandyFont.code).foregroundStyle(Palette.onSurfaceVariant).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                Text(statusLabel).font(CandyFont.labelSmall).foregroundStyle(statusColor)
            }
            if expanded {
                if let input = tool.input { block("Input", input) }
                if let output = tool.output { block("Output", output) }
                if let error = tool.error { block("Error", error) }
            }
            Button(expanded ? "Hide details" : "Show details") {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() }
            }
            .font(CandyFont.labelSmall)
            .padding(.top, 8)
        }
        .padding(12)
        .background(Palette.containerLowest, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.outlineVariant, lineWidth: 1))
    }

    private var icon: String {
        switch tool.name {
        case "bash", "shell": return "terminal"
        case "edit", "write", "patch": return "pencil"
        case "read": return "doc.text"
        case "list", "glob", "grep": return "folder"
        default: return "wrench.and.screwdriver"
        }
    }

    private var statusLabel: String {
        switch tool.status {
        case "completed": return "done"
        case "running": return "running"
        case "streaming", "pending": return "…"
        case "error": return "error"
        default: return tool.status
        }
    }

    private var statusColor: Color {
        switch tool.status {
        case "completed": return Palette.tertiary
        case "error": return Palette.error
        default: return Palette.onSurfaceVariant
        }
    }

    private func block(_ label: String, _ content: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(CandyFont.labelSmall).foregroundStyle(Palette.onSurfaceVariant)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(content).font(CandyFont.code).textSelection(.enabled).padding(8)
            }
            .frame(maxHeight: 280)
            .background(Palette.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(.top, 8)
    }
}

struct PermissionCard: View {
    let request: PermissionRequest
    let onReply: (String, String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Label("Permission requested", systemImage: "hand.raised").font(CandyFont.label)
                Text(request.message ?? "OpenCode wants to \(request.action).").font(CandyFont.bodyMedium)
                if !request.resources.isEmpty {
                    Text(request.resources.joined(separator: "\n")).font(CandyFont.code).foregroundStyle(Palette.onSurfaceVariant)
                }
                HStack(spacing: 8) {
                    Button("Allow once") { onReply(request.id, "once") }
                        .buttonStyle(PrimaryButtonStyle())
                    Button("Always") { onReply(request.id, "always") }
                        .buttonStyle(SecondaryButtonStyle())
                    Button("Reject") { onReply(request.id, "reject") }
                        .font(CandyFont.label)
                        .foregroundStyle(Palette.error)
                        .frame(minWidth: 64, minHeight: 48)
                }
                .padding(.top, 6)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 260)
        .fixedSize(horizontal: false, vertical: true)
        .background(Palette.surfaceVariant, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 16).padding(.vertical, 8)
    }
}

/// A question from the agent (OpenCode's question tool) with its options as buttons.
/// One question with one pick is sent as soon as you tap an option; otherwise "Send" sends them all.
struct QuestionCard: View {
    let question: AgentQuestion
    let onAnswer: ([String: QuestionValue]) async -> Bool
    let onDismiss: () async -> Void

    @State private var picks: [String: [String]] = [:]
    @State private var typed: [String: String] = [:]
    @State private var flags: [String: Bool] = [:]
    @State private var busy = false

    /// A single one-pick question: tapping an option answers it.
    private var instant: Bool { question.fields.count == 1 && question.fields[0].kind == .pick }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label(question.fields.count > 1 ? "The agent has \(question.fields.count) questions" : "The agent has a question",
                      systemImage: "questionmark.bubble")
                    .font(CandyFont.label)
                ForEach(question.fields) { field in
                    fieldView(field)
                }
                HStack(spacing: 8) {
                    if !instant || question.fields[0].custom {
                        Button("Send") { send(collect()) }
                            .buttonStyle(PrimaryButtonStyle())
                            .disabled(busy || collect().count != question.fields.count)
                    }
                    Button("Skip") {
                        busy = true
                        Task { await onDismiss(); busy = false }
                    }
                    .font(CandyFont.label)
                    .foregroundStyle(Palette.onSurfaceVariant)
                    .frame(minWidth: 64, minHeight: 48)
                    .disabled(busy)
                    if busy { ProgressView().padding(.leading, 4) }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 420)
        .fixedSize(horizontal: false, vertical: true)
        .background(Palette.surfaceVariant, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    @ViewBuilder
    private func fieldView(_ field: AgentQuestion.Field) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title = field.title, title != field.text {
                Text(title.uppercased())
                    .font(CandyFont.labelSmall)
                    .foregroundStyle(Palette.onSurfaceVariant)
            }
            Text(field.text).font(CandyFont.bodyMedium)
            switch field.kind {
            case .pick, .pickMany:
                if field.kind == .pickMany {
                    Text("Pick one or more.").font(CandyFont.bodySmall).foregroundStyle(Palette.onSurfaceVariant)
                }
                ForEach(Array(field.options.enumerated()), id: \.offset) { index, option in
                    optionButton(field, option, number: index + 1)
                }
                if field.custom {
                    input(field, placeholder: "Or type your own answer")
                }
            case .yesNo:
                HStack(spacing: 8) {
                    choice("Yes", selected: flags[field.key] == true) { flags[field.key] = true }
                    choice("No", selected: flags[field.key] == false) { flags[field.key] = false }
                }
            case .number:
                input(field, placeholder: "Number").keyboardType(.decimalPad)
            case .text:
                input(field, placeholder: "Your answer")
            }
        }
    }

    private func optionButton(_ field: AgentQuestion.Field, _ option: AgentQuestion.Option, number: Int) -> some View {
        let selected = picks[field.key, default: []].contains(option.value)
        return Button {
            select(field, option)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Text("\(number)")
                    .font(CandyFont.labelSmall)
                    .foregroundStyle(selected ? Palette.onPrimary : Palette.onBackground)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(selected ? Palette.primary : Palette.containerHighest))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(option.plainLabel)
                            .font(CandyFont.label)
                            .foregroundStyle(Palette.onBackground)
                        if option.recommended {
                            Text("Recommended")
                                .font(CandyFont.labelSmall)
                                .foregroundStyle(Palette.tertiary)
                        }
                    }
                    if let detail = option.detail {
                        Text(detail)
                            .font(CandyFont.bodySmall)
                            .foregroundStyle(Palette.onSurfaceVariant)
                    }
                }
                Spacer(minLength: 0)
                if field.kind == .pickMany {
                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                        .foregroundStyle(selected ? Palette.primary : Palette.onSurfaceVariant)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Palette.primaryContainer : Palette.containerLowest,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }

    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(CandyFont.label)
                .foregroundStyle(selected ? Palette.onPrimary : Palette.onBackground)
                .frame(minWidth: 72, minHeight: 40)
                .background(selected ? Palette.primary : Palette.containerLowest,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }

    private func input(_ field: AgentQuestion.Field, placeholder: String) -> some View {
        TextField(placeholder, text: Binding(
            get: { typed[field.key] ?? "" },
            set: { text in
                typed[field.key] = text
                // Typing your own answer replaces a single pick.
                if field.kind == .pick, !text.trimmed().isEmpty { picks[field.key] = nil }
            }
        ), axis: .vertical)
        .font(CandyFont.body)
        .padding(10)
        .background(Palette.containerLowest, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .disabled(busy)
    }

    private func select(_ field: AgentQuestion.Field, _ option: AgentQuestion.Option) {
        if field.kind == .pickMany {
            var list = picks[field.key, default: []]
            if let index = list.firstIndex(of: option.value) { list.remove(at: index) } else { list.append(option.value) }
            picks[field.key] = list
        } else {
            picks[field.key] = [option.value]
            typed[field.key] = nil
            if instant { send([field.key: .text(option.value)]) }
        }
    }

    /// The answers given so far, one per answered field.
    private func collect() -> [String: QuestionValue] {
        var answers: [String: QuestionValue] = [:]
        for field in question.fields {
            let own = (typed[field.key] ?? "").trimmed()
            switch field.kind {
            case .pick:
                if !own.isEmpty { answers[field.key] = .text(own) }
                else if let pick = picks[field.key]?.first { answers[field.key] = .text(pick) }
            case .pickMany:
                var list = picks[field.key] ?? []
                if !own.isEmpty { list.append(own) }
                if !list.isEmpty { answers[field.key] = .list(list) }
            case .yesNo:
                if let flag = flags[field.key] { answers[field.key] = .flag(flag) }
            case .number:
                if let number = Double(own.replacingOccurrences(of: ",", with: ".")) { answers[field.key] = .number(number) }
            case .text:
                if !own.isEmpty { answers[field.key] = .text(own) }
            }
        }
        return answers
    }

    private func send(_ answers: [String: QuestionValue]) {
        guard !busy, answers.count == question.fields.count else { return }
        busy = true
        Task {
            _ = await onAnswer(answers)
            busy = false
        }
    }
}

/// A screenshot Candy took directly on the PC: capturing, the picture, or what went wrong.
struct LocalShotCard: View {
    let shot: LocalShot
    let load: (String) async throws -> Data
    let onZoom: (UIImage) -> Void
    let onRetry: () -> Void
    let onAskAgent: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(shot.kind == .app ? "Screenshot of the app" : "Screenshot of your PC", systemImage: "camera")
                .font(CandyFont.labelSmall)
                .foregroundStyle(Palette.onSurfaceVariant)
            switch shot.state {
            case .capturing:
                HStack(spacing: 10) {
                    ProgressView()
                    Text(shot.kind == .app ? "Opening your app…" : "Capturing your screen…").font(CandyFont.bodyMedium)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.containerLowest, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.outlineVariant, lineWidth: 1))
            case .ready(let path, let note):
                ScreenshotCard(path: path, load: load, onZoom: onZoom)
                if let note {
                    Text(note).font(CandyFont.bodySmall).foregroundStyle(Palette.onSurfaceVariant)
                }
            case .failed(let message):
                VStack(alignment: .leading, spacing: 12) {
                    Text(message).font(CandyFont.bodyMedium)
                    HStack(spacing: 10) {
                        Button("Try again", action: onRetry).buttonStyle(SecondaryButtonStyle())
                        Button("Ask the agent", action: onAskAgent).buttonStyle(SecondaryButtonStyle())
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.containerLowest, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.outlineVariant, lineWidth: 1))
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// A screenshot the agent saved, loaded from the PC. Tap to view full screen.
struct ScreenshotCard: View {
    let path: String
    let load: (String) async throws -> Data
    let onZoom: (UIImage) -> Void

    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if let image {
                Button { onZoom(image) } label: {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 420)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Screenshot from your PC. Double-tap to zoom.")
            } else if failed {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Couldn't load the screenshot yet.").font(CandyFont.bodyMedium)
                    Text(path).font(CandyFont.code).foregroundStyle(Palette.onSurfaceVariant)
                    Button("Try again") { attempt += 1 }.font(CandyFont.label)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 160)
            }
        }
        .background(Palette.containerLowest)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.outlineVariant, lineWidth: 1))
        .task(id: attempt) {
            failed = false
            do {
                let data = try await load(path)
                let decoded = await Task.detached(priority: .userInitiated) { Self.downsample(data) }.value
                image = decoded
                failed = decoded == nil
            } catch is CancellationError {
            } catch {
                failed = true
            }
        }
    }

    /// Decodes at most ~2048 px on the long side so a 4K screen capture can't exhaust memory.
    nonisolated static func downsample(_ data: Data, maxPixel: Int = 2048) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}
