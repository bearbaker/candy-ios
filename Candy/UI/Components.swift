import SwiftUI

/// The Candy mark: an outlined wrapped sweet (24×24 design grid).
struct CandyMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24
        let ox = rect.midX - 12 * s, oy = rect.midY - 12 * s
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
        var path = Path()
        path.addEllipse(in: CGRect(x: ox + 7 * s, y: oy + 7.8 * s, width: 10 * s, height: 8.4 * s))
        // Left and right wrapper twists
        path.move(to: p(7.3, 10.5)); path.addLine(to: p(3.2, 7.6))
        path.addQuadCurve(to: p(3.2, 16.4), control: p(2.3, 12)); path.addLine(to: p(7.3, 13.5))
        path.move(to: p(16.7, 10.5)); path.addLine(to: p(20.8, 7.6))
        path.addQuadCurve(to: p(20.8, 16.4), control: p(21.7, 12)); path.addLine(to: p(16.7, 13.5))
        // Stripes
        path.move(to: p(11, 8.2)); path.addQuadCurve(to: p(11, 15.8), control: p(9.6, 12))
        path.move(to: p(14.2, 8.6)); path.addQuadCurve(to: p(14.2, 15.4), control: p(13, 12))
        return path
    }
}

/// The Candy logo: the outlined sweet on a lemon tile.
struct CandyLogo: View {
    var size: CGFloat = 28

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.34, style: .continuous)
            .fill(Candy.lemon)
            .frame(width: size, height: size)
            .overlay {
                CandyMarkShape()
                    .stroke(Candy.plum, style: StrokeStyle(lineWidth: max(1.2, size * 0.6 / 12), lineCap: .round, lineJoin: .round))
                    .frame(width: size * 0.6, height: size * 0.6)
            }
            .accessibilityHidden(true)
    }
}

/// A small reward when the agent finishes: "Done in 42s · sweet".
struct DonePill: View {
    let seconds: Int

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 3) {
                ForEach(Array([Candy.raspberry, Candy.grape, Candy.mint, Candy.lemon].enumerated()), id: \.offset) { _, c in
                    Circle().fill(c).frame(width: 6, height: 6)
                }
            }
            Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
            (Text(seconds > 0 ? "Done in \(TimeFormat.duration(seconds)) · " : "Done · ").foregroundColor(.white)
             + Text("sweet").foregroundColor(Candy.lemon))
                .font(CandyFont.label)
        }
        .padding(.leading, 12).padding(.trailing, 16).padding(.vertical, 10)
        .background(Candy.plum, in: Capsule())
        .shadow(color: Candy.plum.opacity(0.35), radius: 12, y: 4)
    }
}

struct ErrorBanner: View {
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle").font(.system(size: 15))
            Text(message).font(CandyFont.bodySmall).frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(Palette.onErrorContainer)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(Palette.errorContainer)
    }
}

/// Three-dot "thinking" pulse, used while the agent is running.
struct WorkingIndicator: View {
    @State private var on = false

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .fill(Palette.primary)
                        .frame(width: 5, height: 5)
                        .opacity(on ? 1 : 0.25)
                        .animation(.easeInOut(duration: 0.6).repeatForever().delay(Double(i) * 0.17), value: on)
                }
            }
            Text("Candy is working…").font(CandyFont.bodySmall).foregroundStyle(Palette.onSurfaceVariant)
            Spacer()
        }
        .onAppear { on = true }
        .accessibilityElement(children: .combine)
    }
}

/// Placeholder rows shown while a list loads, so the screen keeps its shape.
struct SkeletonList: View {
    var rows = 7
    @State private var dim = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<rows, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 9) {
                    RoundedRectangle(cornerRadius: 6).frame(width: 200, height: 13)
                    RoundedRectangle(cornerRadius: 6).frame(width: 120, height: 10)
                }
                .foregroundStyle(Palette.onSurfaceVariant)
                .opacity(dim ? 0.3 : 0.7)
                .padding(.horizontal, 16).padding(.vertical, 14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { withAnimation(.linear(duration: 0.9).repeatForever()) { dim = true } }
        .accessibilityLabel("Loading")
    }
}

struct EmptyState: View {
    let title: String
    let subtitle: String
    var systemImage: String? = nil

    var body: some View {
        VStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 26))
                    .foregroundStyle(Palette.onSurfaceVariant)
                    .frame(width: 64, height: 64)
                    .background(Palette.containerHigh, in: Circle())
                    .padding(.bottom, 12)
            }
            Text(title).font(CandyFont.titleSmall)
            Text(subtitle).font(CandyFont.bodyMedium).foregroundStyle(Palette.onSurfaceVariant).multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - The candy orb (mic and call)

/// The glossy lemon → raspberry → grape sweet used only for the mic.
/// While `swirling`, the colours roll around inside the sweet; the shine stays put.
struct CandyOrb: View {
    var swirling = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !swirling)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let (x, y) = Self.highlight(swirl: swirling ? (t.truncatingRemainder(dividingBy: 2.4)) / 2.4 : -1)
            GeometryReader { geo in
                let size = max(geo.size.width, geo.size.height)
                ZStack {
                    Circle().fill(RadialGradient(
                        stops: [
                            .init(color: Candy.lemonLight, location: 0),
                            .init(color: Candy.pink, location: 0.26),
                            .init(color: Candy.raspberry, location: 0.5),
                            .init(color: Candy.grape, location: 1),
                        ],
                        center: UnitPoint(x: x, y: y), startRadius: 0, endRadius: size * 0.95))
                    Circle().fill(LinearGradient(
                        stops: [.init(color: .white.opacity(0.35), location: 0), .init(color: .clear, location: 0.35)],
                        startPoint: .top, endPoint: .bottom))
                }
            }
        }
    }

    /// Where the bright spot sits, as fractions of the orb. `swirl` < 0 is the resting spot;
    /// 0…1 walks it once around the centre, starting at the resting spot so it never jumps.
    static func highlight(swirl: Double) -> (Double, Double) {
        if swirl < 0 { return (0.3, 0.24) }
        let start = atan2(-0.26, -0.2)
        let orbit = 0.328
        let angle = start + swirl * 2 * .pi
        return (0.5 + cos(angle) * orbit, 0.5 + sin(angle) * orbit)
    }
}

/// Soft rings that grow with the voice level.
struct ListeningHalo: View {
    var level: Double

    var body: some View {
        ZStack {
            Circle().fill(Palette.primary.opacity(0.14)).scaleEffect(1 + 0.35 * level)
            Circle().fill(Palette.primary.opacity(0.10)).scaleEffect(1 + 0.6 * level)
        }
        .animation(.easeOut(duration: 0.12), value: level)
    }
}

/// A slowly turning arc, shown while waiting.
struct ThinkingRing: View {
    @State private var spin = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.28)
            .stroke(Candy.lemon, style: StrokeStyle(lineWidth: 4, lineCap: .round))
            .rotationEffect(.degrees(spin ? 360 : 0))
            .animation(.linear(duration: 1.2).repeatForever(autoreverses: false), value: spin)
            .onAppear { spin = true }
    }
}

/// Filled, rounded primary button.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(CandyFont.label)
            .foregroundStyle(Palette.onPrimary)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Palette.primary.opacity(enabled ? 1 : 0.4), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
    }
}

/// Outlined, rounded secondary button.
struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(CandyFont.label)
            .foregroundStyle(Palette.primary)
            .frame(maxWidth: .infinity, minHeight: 48)
            .overlay(Capsule().stroke(Palette.outline, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
