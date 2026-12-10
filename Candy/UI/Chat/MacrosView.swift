import SwiftUI
import UIKit

/// Lists the Chrome macros recorded on the PC. Tap one (fill its params) to replay it; the result
/// appears in the chat. Runs through OpenCode's shell API, so no model or tokens are involved.
struct MacrosSheet: View {
    let model: ChatModel
    @Environment(\.dismiss) private var dismiss

    private enum Phase: Equatable {
        case loading
        case loaded(Macros.ListOutcome)
    }

    @State private var phase: Phase = .loading
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .loading:
                    ProgressView("Reading your macros…")
                        .font(CandyFont.bodyMedium)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .loaded(let outcome):
                    content(outcome)
                }
            }
            .navigationTitle("Macros")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { attempt += 1 } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("Reload macros")
                        .disabled(phase == .loading)
                }
            }
            .navigationDestination(for: String.self) { name in
                if case .loaded(.ok(let macros)) = phase, let macro = macros.first(where: { $0.name == name }) {
                    MacroParamsForm(macro: macro) { params in run(macro, params) }
                }
            }
        }
        .task(id: attempt) {
            phase = .loading
            phase = .loaded(await model.loadMacros())
        }
    }

    @ViewBuilder
    private func content(_ outcome: Macros.ListOutcome) -> some View {
        switch outcome {
        case .ok(let macros) where macros.isEmpty:
            message(title: "No macros yet",
                    text: "On your PC, run  node ~/.candy/macro/macro.mjs record <name> <url>, do the task in Chrome, then click Stop.",
                    icon: "record.circle")
        case .ok(let macros):
            List {
                Section {
                    ForEach(macros) { macro in
                        if macro.params.isEmpty {
                            Button { run(macro, [:]) } label: { row(macro) }
                                .buttonStyle(.plain)
                        } else {
                            NavigationLink(value: macro.name) { row(macro) }
                        }
                    }
                } footer: {
                    Text("Macros run in Chrome on your PC. No AI involved, so they're fast and free.")
                        .font(CandyFont.bodySmall)
                }
            }
        case .notInstalled:
            message(title: "Macros aren't set up on this PC", text: Macros.setupHint, icon: "wrench.and.screwdriver")
        case .noNode:
            message(title: "Node.js is missing", text: "Install Node.js on your PC, then try again.", icon: "exclamationmark.triangle")
        case .failed(let error):
            message(title: "Couldn't load macros", text: error, icon: "exclamationmark.triangle")
        }
    }

    private func row(_ macro: Macros.Info) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "play.rectangle.fill")
                .font(.system(size: 18))
                .foregroundStyle(Palette.primary)
                .frame(width: 36, height: 36)
                .background(Palette.primaryContainer, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(macro.description.isEmpty ? macro.title : macro.description)
                    .font(CandyFont.label).lineLimit(2)
                Text(macro.params.isEmpty ? macro.name : "\(macro.name) · " + macro.params.map { "{\($0)}" }.joined(separator: " "))
                    .font(CandyFont.code).foregroundStyle(Palette.onSurfaceVariant).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(macro.params.isEmpty ? "Runs this macro on your PC" : "Fill in its details, then run it")
    }

    private func message(title: String, text: String, icon: String) -> some View {
        VStack(spacing: 16) {
            EmptyState(title: title, subtitle: text, systemImage: icon)
            Button("Try again") { attempt += 1 }
                .buttonStyle(SecondaryButtonStyle())
                .frame(maxWidth: 220)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func run(_ macro: Macros.Info, _ params: [String: String]) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        model.runMacro(macro, params: params)
        dismiss()
    }
}

/// One text field per macro param, then Run.
private struct MacroParamsForm: View {
    let macro: Macros.Info
    let onRun: ([String: String]) -> Void

    @State private var values: [String: String] = [:]
    @FocusState private var focused: String?

    private var ready: Bool {
        macro.params.allSatisfy { !(values[$0] ?? "").trimmed().isEmpty }
    }

    var body: some View {
        Form {
            Section {
                ForEach(macro.params, id: \.self) { key in
                    TextField(key.replacingOccurrences(of: "_", with: " ").capitalized, text: binding(key))
                        .font(CandyFont.body)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focused, equals: key)
                        .submitLabel(key == macro.params.last ? .go : .next)
                        .onSubmit {
                            if let index = macro.params.firstIndex(of: key), index + 1 < macro.params.count {
                                focused = macro.params[index + 1]
                            } else if ready {
                                run()
                            }
                        }
                }
            } header: {
                Text(macro.description.isEmpty ? macro.title : macro.description)
            }
            Section {
                Button("Run on my PC", action: run)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(!ready)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        }
        .navigationTitle(macro.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { focused = macro.params.first }
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { values[key] ?? "" }, set: { values[key] = $0 })
    }

    private func run() {
        guard ready else { return }
        onRun(values.mapValues { $0.trimmed() })
    }
}

/// A macro replayed in this chat: running, or the result with read-back text and a screenshot.
struct MacroRunCard: View {
    let item: MacroRunItem
    let load: (String) async throws -> Data
    let onZoom: (UIImage) -> Void
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(header, systemImage: "play.rectangle")
                .font(CandyFont.labelSmall)
                .foregroundStyle(Palette.onSurfaceVariant)
                .lineLimit(1)
            switch item.state {
            case .running:
                box {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Running in Chrome on your PC…").font(CandyFont.bodyMedium)
                    }
                }
            case .finished(let run, let shot):
                box {
                    VStack(alignment: .leading, spacing: 10) {
                        status(run)
                        ForEach(run.extracted.indices, id: \.self) { index in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(run.extracted[index].key).font(CandyFont.labelSmall).foregroundStyle(Palette.onSurfaceVariant)
                                Text(run.extracted[index].value).font(CandyFont.body).textSelection(.enabled)
                            }
                        }
                        if !run.ok {
                            Button("Run again", action: onRetry).buttonStyle(SecondaryButtonStyle())
                        }
                    }
                }
                ScreenshotCard(path: shot, load: load, onZoom: onZoom)
            case .failed(let message):
                box {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(message).font(CandyFont.bodyMedium)
                        Button("Try again", action: onRetry).buttonStyle(SecondaryButtonStyle())
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var header: String {
        let values = item.macro.params.compactMap { item.params[$0] }.filter { !$0.isEmpty }
        return "Macro: \(item.macro.name)" + (values.isEmpty ? "" : " · " + values.joined(separator: ", "))
    }

    @ViewBuilder
    private func status(_ run: Macros.Run) -> some View {
        if run.ok {
            Label {
                Text("Done" + (run.ms.map { String(format: " in %.1fs", Double($0) / 1000) } ?? ""))
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.tertiary)
            }
            .font(CandyFont.label)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Label {
                    Text(run.failedStep.map { "Stopped at step \($0) of \(run.stepsTotal)" } ?? "Stopped")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.error)
                }
                .font(CandyFont.label)
                if let error = run.error {
                    Text(error).font(CandyFont.bodySmall).foregroundStyle(Palette.onSurfaceVariant)
                }
            }
        }
    }

    private func box<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.containerLowest, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.outlineVariant, lineWidth: 1))
    }
}
