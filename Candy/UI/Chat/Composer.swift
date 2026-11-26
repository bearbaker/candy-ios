import SwiftUI
import UIKit

/// The message box: draft editor, mic, voice-mode picker and send.
struct Composer: View {
    let model: ChatModel
    @State private var pickingModel = false

    private var voice: VoiceInput { model.voice }
    private var ownVoice: Bool { voice.status.owner == model.voiceOwner }
    private var busy: Bool { ownVoice && voice.status.busy }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !busy {
                ModelPill(label: model.modelLabel) { pickingModel = true }
            }
            if busy { voiceStatus }
            if ownVoice, voice.status.phase == .error {
                HStack {
                    Text(voice.status.message ?? "").font(CandyFont.bodySmall).foregroundStyle(Palette.error)
                    Spacer()
                    Button("Dismiss") { voice.dismissError() }.font(CandyFont.label)
                }
            }

            DraftEditor(
                value: model.displayedDraft,
                editable: !busy && !model.sending,
                placeholder: busy ? "Start speaking — your words appear here…" : "Ask Candy to build something…",
                onChange: { model.editDraft($0) }
            )
            .background(Palette.containerLowest, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Palette.outline, lineWidth: 1))

            HStack(spacing: 8) {
                MicButton(model: model)
                if model.canUndoVoice && !busy && !model.sending {
                    Button("Undo dictation") { model.undoVoice() }.font(CandyFont.label)
                } else if !busy {
                    VoiceModeMenu(voice: voice).disabled(model.sending)
                }
                Spacer()
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    model.send()
                } label: {
                    Group {
                        if model.sending { ProgressView().tint(Palette.onPrimary) }
                        else { Image(systemName: "arrow.up").font(.system(size: 18, weight: .bold)) }
                    }
                    .foregroundStyle(Palette.onPrimary)
                    .frame(width: 46, height: 46)
                    .background(Palette.primary.opacity(canSend ? 1 : 0.35), in: Circle())
                }
                .disabled(!canSend)
                .accessibilityLabel("Send message")
            }
        }
        .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 8)
        .background(Palette.background)
        .sheet(isPresented: $pickingModel) { ModelPickerSheet(model: model) }
    }

    private var canSend: Bool {
        !model.draft.text.trimmed().isEmpty && !model.sending && !voice.status.busy
    }

    private var voiceStatus: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text(phaseLabel).font(CandyFont.label).foregroundStyle(Palette.primary)
                if voice.status.phase == .recording {
                    HStack(spacing: 8) {
                        ProgressView(value: Double(voice.level)).frame(width: 64).tint(Palette.primary)
                        Text(String(format: "%d:%02d", voice.seconds / 60, voice.seconds % 60) + " · Pause anytime, tap stop when done")
                            .font(CandyFont.labelSmall).foregroundStyle(Palette.onSurfaceVariant)
                    }
                }
            }
            Spacer()
            Button("Cancel") { voice.cancel(owner: model.voiceOwner) }.font(CandyFont.label)
        }
        .padding(.horizontal, 4)
    }

    private var phaseLabel: String {
        switch voice.status.phase {
        case .starting: return "Preparing microphone…"
        case .finishing: return "Finishing dictation…"
        default: return "Listening · \(voice.mode.label)"
        }
    }
}

/// The candy-orb mic. Tap to start; tap again to stop (or to cancel while it's getting ready).
private struct MicButton: View {
    let model: ChatModel

    var body: some View {
        let voice = model.voice
        let own = voice.status.owner == model.voiceOwner
        let phase = own ? voice.status.phase : .idle
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            switch phase {
            case .recording: voice.stop(owner: model.voiceOwner)
            case .starting, .finishing: voice.cancel(owner: model.voiceOwner)
            default:
                voice.dismissError()
                model.startVoice()
            }
        } label: {
            ZStack {
                if phase == .recording { ListeningHalo(level: Double(voice.level)).frame(width: 46, height: 46) }
                CandyOrb(swirling: phase == .recording)
                    .frame(width: 46, height: 46)
                    .clipShape(Circle())
                if phase == .starting || phase == .finishing {
                    ThinkingRing().frame(width: 52, height: 52)
                }
                Image(systemName: phase == .recording ? "stop.fill" : "mic.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.2), radius: 1)
            }
            .frame(width: 54, height: 54)
        }
        .buttonStyle(.plain)
        .disabled(model.sending || (voice.status.busy && !own))
        .accessibilityLabel(phase == .recording ? "Stop dictation" : "Dictate")
    }
}

struct VoiceModeMenu: View {
    let voice: VoiceInput

    var body: some View {
        Menu {
            ForEach(VoiceMode.allCases) { mode in
                Button {
                    voice.setMode(mode)
                } label: {
                    if mode == voice.mode {
                        Label(mode.label, systemImage: "checkmark")
                    } else {
                        Text(mode.label)
                    }
                    Text(mode.hint)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "waveform")
                Text(voice.mode.label).lineLimit(1)
            }
            .font(CandyFont.labelSmall)
            .foregroundStyle(Palette.onSurfaceVariant)
        }
        .disabled(voice.status.busy)
        .accessibilityLabel("Voice input: \(voice.mode.label)")
    }
}

/// A growing UITextView (up to six lines) that reports caret and selection, so
/// dictation can be inserted where the cursor is — SwiftUI's TextField can't on iOS 17.
struct DraftEditor: UIViewRepresentable {
    var value: DraftValue
    var editable: Bool
    var placeholder: String
    var onChange: (DraftValue) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: CandyFont.uiSans(16))
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.textColor = .label
        view.textContainerInset = UIEdgeInsets(top: 13, left: 12, bottom: 13, right: 12)
        view.isScrollEnabled = true
        view.delegate = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let label = UILabel()
        label.font = view.font
        label.textColor = .placeholderText
        label.numberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 17),
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: 13),
            label.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -34),
        ])
        context.coordinator.placeholder = label
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.updating = true
        defer { coordinator.updating = false }
        if view.text != value.text { view.text = value.text }
        let length = ((view.text ?? "") as NSString).length
        let selection = value.selection
        if selection.location + selection.length <= length, view.selectedRange != selection {
            view.selectedRange = selection
        }
        view.isEditable = editable
        if !editable && view.isFirstResponder { view.resignFirstResponder() }
        coordinator.placeholder?.text = placeholder
        coordinator.placeholder?.isHidden = !value.text.isEmpty
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 320
        let fit = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let line = uiView.font?.lineHeight ?? 20
        let insets = uiView.textContainerInset.top + uiView.textContainerInset.bottom
        return CGSize(width: width, height: min(max(fit.height, line + insets), line * 6 + insets))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: DraftEditor
        var updating = false
        weak var placeholder: UILabel?

        init(_ parent: DraftEditor) { self.parent = parent }

        func textViewDidChange(_ view: UITextView) {
            guard !updating else { return }
            placeholder?.isHidden = !view.text.isEmpty
            parent.onChange(DraftValue(view.text, selection: view.selectedRange))
        }

        func textViewDidChangeSelection(_ view: UITextView) {
            guard !updating, view.isFirstResponder, view.selectedRange != parent.value.selection else { return }
            let text = view.text ?? ""
            // Only a caret move; text changes arrive through textViewDidChange.
            guard text == parent.value.text else { return }
            parent.onChange(DraftValue(text, selection: view.selectedRange))
        }
    }
}
