import SwiftUI

/// Full-screen "Call Candy" view. The screen stays on, because iOS blocks the mic in the background.
struct CallView: View {
    let call: CandyCall
    let voice: VoiceInput
    let onEnd: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Text("Candy").font(CandyFont.title).foregroundStyle(.white)
                .padding(.top, 16)
            Button { call.audio.toggleRoute() } label: {
                Label(call.audio.routeLabel.isEmpty ? "Connecting audio…" : call.audio.routeLabel,
                      systemImage: call.audio.bluetooth ? "headphones" : "speaker.wave.2")
                    .font(CandyFont.label)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .overlay(Capsule().stroke(.white.opacity(0.25), lineWidth: 1))
            }
            .padding(.top, 10)
            .accessibilityHint("Switches between your headset and the phone")

            Spacer()

            orb
            Text(phaseLabel).font(CandyFont.bodyMedium).foregroundStyle(Candy.callMuted).padding(.top, 28)

            VStack(spacing: 10) {
                if !call.heard.isEmpty {
                    Text("You: \(call.heard)").font(CandyFont.bodyMedium).foregroundStyle(.white.opacity(0.75))
                        .lineLimit(3)
                }
                if !call.said.isEmpty {
                    Text(call.said).font(CandyFont.titleSmall).foregroundStyle(.white).lineLimit(5)
                }
                if let note = call.note ?? call.audio.issue {
                    Text(note).font(CandyFont.bodySmall).foregroundStyle(Candy.pink)
                }
                if let timing = call.timing {
                    Text(timing).font(CandyFont.labelSmall).foregroundStyle(Candy.callMuted)
                        .accessibilityLabel("Last reply timing: \(timing)")
                }
            }
            .multilineTextAlignment(.center)
            .padding(.top, 24)

            Spacer()

            Button(action: onEnd) {
                Image(systemName: "phone.down.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.white)
                    .frame(width: 72, height: 72)
                    .background(Candy.endCall, in: Circle())
            }
            .accessibilityLabel("End call")
            Text("End call").font(CandyFont.label).foregroundStyle(Candy.callMuted).padding(.top, 8).padding(.bottom, 16)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Candy.callBackground.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
    }

    private var phaseLabel: String {
        if call.muted { return "Muted. Unmute on your watch or lock screen" }
        switch call.phase {
        case .connecting: return "Connecting…"
        case .listening: return "Listening… tap when you're done"
        case .thinking: return call.listeningForCommands ? "Candy is working… say “stop” to interrupt" : "Candy is working…"
        case .speaking: return call.talkOver ? "Speaking… talk or tap to interrupt" : "Speaking… tap to skip"
        }
    }

    private var orb: some View {
        Button { call.tap() } label: {
            ZStack {
                switch call.phase {
                case .listening: ListeningHalo(level: Double(voice.level)).frame(width: 132, height: 132)
                case .speaking: ListeningHalo(level: 0.5).frame(width: 132, height: 132)
                case .thinking, .connecting: ThinkingRing().frame(width: 150, height: 150)
                }
                CandyOrb(swirling: call.phase == .listening || call.phase == .speaking)
                    .frame(width: 132, height: 132)
                    .clipShape(Circle())
                    .shadow(color: Candy.raspberry.opacity(0.4), radius: 16)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(phaseLabel)
    }
}
